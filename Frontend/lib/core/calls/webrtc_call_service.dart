import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:uuid/uuid.dart';

import '../../app/providers.dart';
import '../network/ws_client.dart';
import 'call_bridge.dart';

enum CallPhase {
  idle,
  outgoingRinging,
  incomingRinging,
  connecting,
  connected,
  ended,
}

enum CallMediaType { audio, video }

@immutable
class CallPeer {
  const CallPeer({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;

  factory CallPeer.fromCaller(WsCallCaller caller) {
    return CallPeer(
      id: caller.id,
      username: caller.username,
      displayName:
          caller.displayName.isNotEmpty ? caller.displayName : caller.username,
      avatarUrl: caller.avatarUrl,
    );
  }
}

@immutable
class CallSessionDescription {
  const CallSessionDescription({required this.sdp, required this.type});
  final String sdp;
  final String type;
}

@immutable
class CallIceCandidateData {
  const CallIceCandidateData({
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;
}

@immutable
class CallState {
  const CallState({
    this.phase = CallPhase.idle,
    this.mediaType = CallMediaType.audio,
    this.callId,
    this.conversationId,
    this.peer,
    this.isOutgoing = false,
    this.calleeOnline = false,
    this.isMuted = false,
    this.isSpeakerOn = false,
    this.isCameraOff = false,
    this.isFrontCamera = true,
    this.elapsed = Duration.zero,
    this.connectionRoute = 'ULTRA HD · P2P',
    this.endReason,
    this.hasLocalVideo = false,
    this.hasRemoteVideo = false,
    this.videoUpgradePendingOutgoing = false,
    this.videoUpgradeIncomingRequest = false,
  });

  final CallPhase phase;
  final CallMediaType mediaType;
  final String? callId;
  final String? conversationId;
  final CallPeer? peer;
  final bool isOutgoing;
  final bool calleeOnline;
  final bool isMuted;
  final bool isSpeakerOn;
  final bool isCameraOff;
  final bool isFrontCamera;
  final Duration elapsed;
  final String connectionRoute;
  final String? endReason;
  final bool hasLocalVideo;
  final bool hasRemoteVideo;
  final bool videoUpgradePendingOutgoing;
  final bool videoUpgradeIncomingRequest;

  bool get isActive => phase != CallPhase.idle && phase != CallPhase.ended;
  bool get isVideo => mediaType == CallMediaType.video;

  CallState copyWith({
    CallPhase? phase,
    CallMediaType? mediaType,
    String? callId,
    String? conversationId,
    CallPeer? peer,
    bool? isOutgoing,
    bool? calleeOnline,
    bool? isMuted,
    bool? isSpeakerOn,
    bool? isCameraOff,
    bool? isFrontCamera,
    Duration? elapsed,
    String? connectionRoute,
    String? endReason,
    bool? hasLocalVideo,
    bool? hasRemoteVideo,
    bool? videoUpgradePendingOutgoing,
    bool? videoUpgradeIncomingRequest,
    bool clearEndReason = false,
    bool clearConversationId = false,
  }) {
    return CallState(
      phase: phase ?? this.phase,
      mediaType: mediaType ?? this.mediaType,
      callId: callId ?? this.callId,
      conversationId:
          clearConversationId ? null : (conversationId ?? this.conversationId),
      peer: peer ?? this.peer,
      isOutgoing: isOutgoing ?? this.isOutgoing,
      calleeOnline: calleeOnline ?? this.calleeOnline,
      isMuted: isMuted ?? this.isMuted,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isFrontCamera: isFrontCamera ?? this.isFrontCamera,
      elapsed: elapsed ?? this.elapsed,
      connectionRoute: connectionRoute ?? this.connectionRoute,
      endReason: clearEndReason ? null : (endReason ?? this.endReason),
      hasLocalVideo: hasLocalVideo ?? this.hasLocalVideo,
      hasRemoteVideo: hasRemoteVideo ?? this.hasRemoteVideo,
      videoUpgradePendingOutgoing:
          videoUpgradePendingOutgoing ?? this.videoUpgradePendingOutgoing,
      videoUpgradeIncomingRequest:
          videoUpgradeIncomingRequest ?? this.videoUpgradeIncomingRequest,
    );
  }
}

/// Abstract WebRTC driver so [CallController] can be unit-tested cleanly
/// without camera/microphone or platform-channel hardware.
abstract interface class WebRtcCallDriver {
  RTCVideoRenderer? get localRenderer;
  RTCVideoRenderer? get remoteRenderer;

  Future<void> initialize({
    required List<Map<String, dynamic>> iceServers,
    required CallMediaType mediaType,
    required void Function(CallIceCandidateData candidate) onLocalIceCandidate,
    required void Function(bool hasVideo) onRemoteStream,
    required void Function(bool connected) onConnectionState,
  });

  Future<CallSessionDescription> createOffer();
  Future<CallSessionDescription> createAnswer();
  Future<void> setRemoteDescription(CallSessionDescription description);
  Future<void> addIceCandidate(CallIceCandidateData candidate);
  Future<void> setMuted(bool muted);
  Future<void> setSpeakerOn(bool speakerOn);
  Future<void> setCameraOff(bool cameraOff);
  Future<bool> switchCamera();
  Future<void> upgradeToVideo();
  Future<String?> detectConnectionRoute();
  Future<void> dispose();
}

typedef IceServersFetcher = Future<List<Map<String, dynamic>>> Function();

/// Production `flutter_webrtc` driver configured for ultra-HD 48 kHz Opus
/// (96 kbps maxaveragebitrate, in-band FEC, DTX) and 1080p30 -> 720p30 video.
class DefaultWebRtcCallDriver implements WebRtcCallDriver {
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  final List<MediaStream> _extraLocalStreams = <MediaStream>[];
  bool _ownsLocalStream = true;
  RTCVideoRenderer? _localRenderer;
  RTCVideoRenderer? _remoteRenderer;
  bool _isFrontCamera = true;

  @override
  RTCVideoRenderer? get localRenderer => _localRenderer;

  @override
  RTCVideoRenderer? get remoteRenderer => _remoteRenderer;

  /// Opens a single local audio/video [MediaStream] with VoidChat's ultra-HD
  /// Opus 48 kHz and 1080p30->720p30 constraints.
  static Future<MediaStream> openLocalMediaStream(CallMediaType mediaType) =>
      _openLocalMedia(mediaType);

  /// Initializes this peer connection using a pre-opened shared local stream
  /// (used by mesh group calls so Android Camera2/mic are opened only once).
  Future<void> initializeWithSharedStream({
    required List<Map<String, dynamic>> iceServers,
    required MediaStream sharedLocalStream,
    required void Function(CallIceCandidateData candidate) onLocalIceCandidate,
    required void Function(bool hasVideo) onRemoteStream,
    required void Function(bool connected) onConnectionState,
  }) async {
    await dispose();

    _remoteRenderer = RTCVideoRenderer();
    await _remoteRenderer!.initialize();

    final config = <String, dynamic>{
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 4,
    };

    final pc = await createPeerConnection(config);
    _pc = pc;
    _ownsLocalStream = false;
    _localStream = sharedLocalStream;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      final raw = candidate.candidate;
      if (raw == null || raw.isEmpty) return;
      onLocalIceCandidate(
        CallIceCandidateData(
          candidate: raw,
          sdpMid: candidate.sdpMid,
          sdpMLineIndex: candidate.sdpMLineIndex,
        ),
      );
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) {
        final stream = event.streams.first;
        _remoteRenderer?.srcObject = stream;
        onRemoteStream(stream.getVideoTracks().isNotEmpty);
      } else if (event.track.kind == 'video') {
        onRemoteStream(true);
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        onConnectionState(true);
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        onConnectionState(false);
      }
    };

    for (final track in sharedLocalStream.getTracks()) {
      await pc.addTrack(track, sharedLocalStream);
    }
  }

  @override
  Future<void> initialize({
    required List<Map<String, dynamic>> iceServers,
    required CallMediaType mediaType,
    required void Function(CallIceCandidateData candidate) onLocalIceCandidate,
    required void Function(bool hasVideo) onRemoteStream,
    required void Function(bool connected) onConnectionState,
  }) async {
    await dispose();

    _localRenderer = RTCVideoRenderer();
    _remoteRenderer = RTCVideoRenderer();
    await _localRenderer!.initialize();
    await _remoteRenderer!.initialize();

    final config = <String, dynamic>{
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 4,
    };

    final pc = await createPeerConnection(config);
    _pc = pc;
    _ownsLocalStream = true;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      final raw = candidate.candidate;
      if (raw == null || raw.isEmpty) return;
      onLocalIceCandidate(
        CallIceCandidateData(
          candidate: raw,
          sdpMid: candidate.sdpMid,
          sdpMLineIndex: candidate.sdpMLineIndex,
        ),
      );
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) {
        final stream = event.streams.first;
        _remoteRenderer?.srcObject = stream;
        onRemoteStream(stream.getVideoTracks().isNotEmpty);
      } else if (event.track.kind == 'video') {
        onRemoteStream(true);
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        onConnectionState(true);
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        onConnectionState(false);
      }
    };

    final stream = await _openLocalMedia(mediaType);
    _localStream = stream;
    _localRenderer?.srcObject = stream;
    _isFrontCamera = true;

    for (final track in stream.getTracks()) {
      await pc.addTrack(track, stream);
    }

    await Helper.setSpeakerphoneOn(mediaType == CallMediaType.video);
  }

  static Future<MediaStream> _openLocalMedia(CallMediaType mediaType) async {
    const audioConstraints = <String, dynamic>{
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
      'googHighpassFilter': true,
      'sampleRate': 48000,
    };

    if (mediaType == CallMediaType.audio) {
      return navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': audioConstraints,
        'video': false,
      });
    }

    try {
      return await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': audioConstraints,
        'video': const <String, dynamic>{
          'facingMode': 'user',
          'width': <String, dynamic>{'ideal': 1920, 'min': 640},
          'height': <String, dynamic>{'ideal': 1080, 'min': 480},
          'frameRate': <String, dynamic>{'ideal': 30, 'min': 15},
        },
      });
    } catch (_) {
      return navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': audioConstraints,
        'video': const <String, dynamic>{
          'facingMode': 'user',
          'width': <String, dynamic>{'ideal': 1280},
          'height': <String, dynamic>{'ideal': 720},
          'frameRate': <String, dynamic>{'ideal': 30},
        },
      });
    }
  }

  @override
  Future<CallSessionDescription> createOffer() async {
    final pc = _pc;
    if (pc == null) {
      throw StateError('PeerConnection not initialized.');
    }
    final offer = await pc.createOffer();
    final munged = RTCSessionDescription(
      _mungeOpusSdp(offer.sdp ?? ''),
      offer.type ?? 'offer',
    );
    await pc.setLocalDescription(munged);
    return CallSessionDescription(
      sdp: munged.sdp ?? '',
      type: munged.type ?? 'offer',
    );
  }

  @override
  Future<CallSessionDescription> createAnswer() async {
    final pc = _pc;
    if (pc == null) {
      throw StateError('PeerConnection not initialized.');
    }
    final answer = await pc.createAnswer();
    final munged = RTCSessionDescription(
      _mungeOpusSdp(answer.sdp ?? ''),
      answer.type ?? 'answer',
    );
    await pc.setLocalDescription(munged);
    return CallSessionDescription(
      sdp: munged.sdp ?? '',
      type: munged.type ?? 'answer',
    );
  }

  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {
    final pc = _pc;
    if (pc == null) return;
    await pc.setRemoteDescription(
      RTCSessionDescription(_mungeOpusSdp(description.sdp), description.type),
    );
  }

  @override
  Future<void> addIceCandidate(CallIceCandidateData candidate) async {
    final pc = _pc;
    if (pc == null) return;
    await pc.addCandidate(
      RTCIceCandidate(
        candidate.candidate,
        candidate.sdpMid,
        candidate.sdpMLineIndex,
      ),
    );
  }

  @override
  Future<void> setMuted(bool muted) async {
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = !muted;
    }
  }

  @override
  Future<void> setSpeakerOn(bool speakerOn) async {
    try {
      await Helper.setSpeakerphoneOn(speakerOn);
    } catch (_) {}
  }

  @override
  Future<void> setCameraOff(bool cameraOff) async {
    final tracks = _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = !cameraOff;
    }
  }

  @override
  Future<bool> switchCamera() async {
    final tracks = _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) return _isFrontCamera;
    final switched = await Helper.switchCamera(tracks.first);
    if (switched) {
      _isFrontCamera = !_isFrontCamera;
    }
    return _isFrontCamera;
  }

  @override
  Future<void> upgradeToVideo() async {
    final pc = _pc;
    final stream = _localStream;
    if (pc == null || stream == null) return;
    if (stream.getVideoTracks().isNotEmpty) {
      for (final track in stream.getVideoTracks()) {
        track.enabled = true;
      }
      _localRenderer?.srcObject = null;
      _localRenderer?.srcObject = stream;
      await Helper.setSpeakerphoneOn(true);
      return;
    }

    MediaStream videoStream;
    try {
      videoStream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': false,
        'video': const <String, dynamic>{
          'facingMode': 'user',
          'width': <String, dynamic>{'ideal': 1920, 'min': 640},
          'height': <String, dynamic>{'ideal': 1080, 'min': 480},
          'frameRate': <String, dynamic>{'ideal': 30, 'min': 15},
        },
      });
    } catch (_) {
      videoStream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': false,
        'video': const <String, dynamic>{
          'facingMode': 'user',
          'width': <String, dynamic>{'ideal': 1280, 'min': 640},
          'height': <String, dynamic>{'ideal': 720, 'min': 480},
          'frameRate': <String, dynamic>{'ideal': 30},
        },
      });
    }

    _extraLocalStreams.add(videoStream);
    final videoTracks = videoStream.getVideoTracks();
    final transceivers = await pc.getTransceivers();
    RTCRtpTransceiver? existingVideoTransceiver;
    for (final t in transceivers) {
      if (t.sender.track?.kind == 'video' || t.receiver.track?.kind == 'video') {
        existingVideoTransceiver = t;
        break;
      }
    }

    for (final track in videoTracks) {
      await stream.addTrack(track);
      if (existingVideoTransceiver != null) {
        await existingVideoTransceiver.sender.replaceTrack(track);
        await existingVideoTransceiver.setDirection(TransceiverDirection.SendRecv);
        existingVideoTransceiver = null;
      } else {
        await pc.addTrack(track, stream);
      }
    }

    // Force-rebind with the fresh MediaStream instance so Android SurfaceTexture
    // immediately renders the newly acquired video track.
    _localRenderer?.srcObject = null;
    _localRenderer?.srcObject = videoStream;
    _isFrontCamera = true;
    await Helper.setSpeakerphoneOn(true);
  }

  @override
  Future<String?> detectConnectionRoute() async {
    final pc = _pc;
    if (pc == null) return null;
    try {
      final reports = await pc.getStats();
      String? localCandidateId;
      for (final report in reports) {
        if (report.type == 'candidate-pair') {
          final values = report.values;
          if (values['state'] == 'succeeded' && values['nominated'] == true) {
            localCandidateId = values['localCandidateId'] as String?;
            break;
          }
        }
      }
      if (localCandidateId == null) return null;
      for (final report in reports) {
        if (report.id == localCandidateId) {
          final candidateType = report.values['candidateType'] as String?;
          return candidateType == 'relay'
              ? 'ULTRA HD · RELAY'
              : 'ULTRA HD · P2P';
        }
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> dispose() async {
    final extras = List<MediaStream>.from(_extraLocalStreams);
    _extraLocalStreams.clear();
    for (final extra in extras) {
      for (final track in extra.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await extra.dispose();
      } catch (_) {}
    }

    final stream = _localStream;
    final ownsStream = _ownsLocalStream;
    _localStream = null;
    _ownsLocalStream = true;
    if (stream != null && ownsStream) {
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await stream.dispose();
      } catch (_) {}
    }

    final pc = _pc;
    _pc = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
      try {
        await pc.dispose();
      } catch (_) {}
    }

    final local = _localRenderer;
    _localRenderer = null;
    if (local != null) {
      local.srcObject = null;
      try {
        await local.dispose();
      } catch (_) {}
    }

    final remote = _remoteRenderer;
    _remoteRenderer = null;
    if (remote != null) {
      remote.srcObject = null;
      try {
        await remote.dispose();
      } catch (_) {}
    }
  }

  /// Tunes Opus fmtp parameters for ultra-HD 96 kbps voice with in-band FEC and DTX.
  static String _mungeOpusSdp(String sdp) {
    if (sdp.isEmpty) return sdp;
    final opusMatch = RegExp(r'a=rtpmap:(\d+)\s+opus/48000/2', caseSensitive: false)
        .firstMatch(sdp);
    if (opusMatch == null) return sdp;
    final payloadType = opusMatch.group(1)!;
    const tuned =
        'maxaveragebitrate=96000;useinbandfec=1;usedtx=1;stereo=0;cbr=0';
    final fmtpRegex = RegExp('a=fmtp:$payloadType ([^\\r\\n]+)');
    if (fmtpRegex.hasMatch(sdp)) {
      return sdp.replaceFirstMapped(fmtpRegex, (m) {
        final existing = m.group(1) ?? '';
        if (existing.contains('maxaveragebitrate=')) {
          return 'a=fmtp:$payloadType $existing';
        }
        return 'a=fmtp:$payloadType $existing;$tuned';
      });
    }
    return sdp.replaceFirst(
      opusMatch.group(0)!,
      '${opusMatch.group(0)!}\r\na=fmtp:$payloadType minptime=10;$tuned',
    );
  }
}

/// Manages the complete pure-WebRTC 1:1 call state machine and WS signaling.
class CallController extends Notifier<CallState> {
  static const Uuid _uuid = Uuid();
  static const Duration _endedDismissDelay = Duration(milliseconds: 1400);

  StreamSubscription<WsServerEvent>? _wsSub;
  StreamSubscription<void>? _endActiveSub;
  Timer? _elapsedTimer;
  Timer? _endedTimer;
  Timer? _ringTimeoutTimer;

  WebRtcCallDriver? _driver;
  Future<void>? _pendingUpgradeFuture;
  bool _remoteDescriptionSet = false;
  final List<CallIceCandidateData> _bufferedRemoteIce = <CallIceCandidateData>[];
  String? _activeCallId;
  bool _pendingAutoAccept = false;

  RTCVideoRenderer? get localRenderer => _driver?.localRenderer;
  RTCVideoRenderer? get remoteRenderer => _driver?.remoteRenderer;

  @override
  CallState build() {
    final ws = ref.watch(wsClientProvider);
    final bridge = ref.watch(callNativeBridgeProvider);

    _wsSub?.cancel();
    _wsSub = ws.events.listen(_onWsEvent);

    _endActiveSub?.cancel();
    _endActiveSub = bridge.endActiveCallRequests.listen((_) {
      if (state.isActive) {
        unawaited(endCall(reason: 'ended'));
      }
    });

    ref.onDispose(() {
      _wsSub?.cancel();
      _endActiveSub?.cancel();
      _elapsedTimer?.cancel();
      _endedTimer?.cancel();
      _ringTimeoutTimer?.cancel();
      unawaited(bridge.stopRingback());
      unawaited(bridge.exitActiveCallMode());
      unawaited(_driver?.dispose());
      _driver = null;
    });

    return const CallState();
  }

  Future<void> startCall({
    required CallPeer peer,
    required CallMediaType mediaType,
    String? conversationId,
  }) async {
    if (state.isActive) return;
    _endedTimer?.cancel();

    final callId = _uuid.v4();
    _activeCallId = callId;
    _remoteDescriptionSet = false;
    _bufferedRemoteIce.clear();
    _pendingAutoAccept = false;

    state = CallState(
      phase: CallPhase.outgoingRinging,
      mediaType: mediaType,
      callId: callId,
      conversationId: conversationId,
      peer: peer,
      isOutgoing: true,
      isSpeakerOn: mediaType == CallMediaType.video,
      hasLocalVideo: mediaType == CallMediaType.video,
    );

    final ws = ref.read(wsClientProvider);
    if (!ws.isConnected) {
      await ws.connect();
    }
    ws.sendCallInvite(
      callId: callId,
      targetUserId: peer.id,
      mediaType: mediaType == CallMediaType.video ? 'video' : 'audio',
      conversationId: conversationId,
    );

    unawaited(ref.read(callNativeBridgeProvider).startRingback());
    _startRingTimeout(callId);
  }

  Future<void> handlePendingNativeCall(PendingNativeCall pending) async {
    final event = pending.incoming;
    if (event == null) return;
    if (_activeCallId == event.callId && state.isActive) {
      if (pending.action == 'accept' &&
          state.phase == CallPhase.incomingRinging) {
        await acceptCall();
      }
      return;
    }

    _handleIncomingInvite(event);
    if (pending.action == 'accept') {
      _pendingAutoAccept = true;
      final ws = ref.read(wsClientProvider);
      if (!ws.isConnected) {
        await ws.connect();
      }
      if (ref.mounted &&
          _activeCallId == event.callId &&
          state.phase == CallPhase.incomingRinging) {
        _pendingAutoAccept = false;
        await acceptCall();
      }
    }
  }

  Future<void> acceptCall() async {
    final callId = state.callId;
    if (callId == null || state.phase != CallPhase.incomingRinging) return;

    _ringTimeoutTimer?.cancel();
    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(bridge.stopRingback());
    unawaited(bridge.dismissIncomingCall(callId: callId));
    unawaited(
      bridge.enterActiveCallMode(
        peerName: state.peer?.displayName ?? 'VoidChat call',
        mediaType: state.isVideo ? 'video' : 'audio',
      ),
    );

    state = state.copyWith(
      phase: CallPhase.connecting,
      hasLocalVideo: state.isVideo,
      isSpeakerOn: state.isVideo,
    );

    final ws = ref.read(wsClientProvider);
    if (!ws.isConnected) {
      await ws.connect();
    }

    await _prepareDriver(callId: callId, mediaType: state.mediaType);
    if (!ref.mounted || _activeCallId != callId) return;
    ws.sendCallAccept(callId: callId);
  }

  Future<void> declineCall({String reason = 'declined'}) async {
    final callId = state.callId;
    if (callId == null) return;
    unawaited(ref.read(callNativeBridgeProvider).dismissIncomingCall(callId: callId));
    ref.read(wsClientProvider).sendCallDecline(callId: callId, reason: reason);
    await _finishCall(reason: reason);
  }

  Future<void> endCall({String reason = 'ended'}) async {
    final callId = state.callId;
    if (callId != null) {
      unawaited(ref.read(callNativeBridgeProvider).dismissIncomingCall(callId: callId));
      ref.read(wsClientProvider).sendCallEnd(callId: callId, reason: reason);
    }
    await _finishCall(reason: reason);
  }

  Future<void> toggleMute() async {
    final next = !state.isMuted;
    await _driver?.setMuted(next);
    if (ref.mounted) {
      state = state.copyWith(isMuted: next);
    }
  }

  Future<void> toggleSpeaker() async {
    final next = !state.isSpeakerOn;
    await _driver?.setSpeakerOn(next);
    if (ref.mounted) {
      state = state.copyWith(isSpeakerOn: next);
    }
  }

  Future<void> toggleCamera() async {
    if (!state.isVideo) return;
    final next = !state.isCameraOff;
    await _driver?.setCameraOff(next);
    if (ref.mounted) {
      state = state.copyWith(isCameraOff: next, hasLocalVideo: !next);
    }
  }

  Future<void> switchCamera() async {
    if (!state.isVideo) return;
    final driver = _driver;
    if (driver == null) return;
    final isFront = await driver.switchCamera();
    if (ref.mounted) {
      state = state.copyWith(isFrontCamera: isFront);
    }
  }

  void clearEndedState() {
    _endedTimer?.cancel();
    if (state.phase == CallPhase.ended) {
      state = const CallState();
    }
  }

  void requestVideoUpgrade() {
    final callId = _activeCallId;
    if (callId == null ||
        state.phase != CallPhase.connected ||
        state.isVideo ||
        state.videoUpgradePendingOutgoing) {
      return;
    }
    state = state.copyWith(videoUpgradePendingOutgoing: true);
    ref.read(wsClientProvider).sendCallVideoUpgradeRequest(callId);
  }

  Future<void> respondVideoUpgrade(bool accepted) async {
    final callId = _activeCallId;
    if (callId == null) return;
    state = state.copyWith(videoUpgradeIncomingRequest: false);
    ref.read(wsClientProvider).sendCallVideoUpgradeResponse(
          callId,
          accepted: accepted,
        );
    if (accepted) {
      await _upgradeLocalCallToVideo(sendOffer: false);
    }
  }

  void addParticipantToCall(String targetUserId) {
    final callId = _activeCallId;
    if (callId == null || !state.isActive) return;
    ref.read(wsClientProvider).sendCallAddParticipant(
          callId: callId,
          targetUserId: targetUserId,
        );
  }

  void _onWsEvent(WsServerEvent event) {
    switch (event) {
      case WsCallIncomingEvent():
        _handleIncomingInvite(event);
      case WsCallRingingEvent():
        if (event.callId == _activeCallId &&
            state.phase == CallPhase.outgoingRinging) {
          state = state.copyWith(calleeOnline: event.calleeOnline);
        }
      case WsCallAcceptedEvent():
        if (event.callId == _activeCallId && state.isOutgoing) {
          unawaited(_handleRemoteAccepted(event.callId));
        }
      case WsCallDeclinedEvent():
        if (event.callId == _activeCallId) {
          unawaited(_finishCall(reason: event.reason));
        }
      case WsCallEndedEvent():
        if (event.callId == _activeCallId) {
          unawaited(_finishCall(reason: event.reason));
        }
      case WsCallOfferEvent():
        if (event.callId == _activeCallId) {
          unawaited(_handleRemoteOffer(event));
        }
      case WsCallAnswerEvent():
        if (event.callId == _activeCallId) {
          unawaited(_handleRemoteAnswer(event));
        }
      case WsCallIceEvent():
        if (event.callId == _activeCallId) {
          unawaited(_handleRemoteIce(event));
        }
      case WsCallVideoUpgradeRequestEvent():
        if (event.callId == _activeCallId &&
            state.phase == CallPhase.connected &&
            !state.isVideo) {
          state = state.copyWith(videoUpgradeIncomingRequest: true);
        }
      case WsCallVideoUpgradeResponseEvent():
        if (event.callId == _activeCallId) {
          state = state.copyWith(videoUpgradePendingOutgoing: false);
          if (event.accepted) {
            unawaited(_upgradeLocalCallToVideo(sendOffer: true));
          }
        }
      case WsCallPromotedToConferenceEvent():
        if (event.callId == _activeCallId) {
          unawaited(_adoptConferencePromotion(event));
        }
      default:
        break;
    }
  }

  Future<void> _upgradeLocalCallToVideo({required bool sendOffer}) {
    final callId = _activeCallId;
    final driver = _driver;
    if (callId == null || driver == null) return Future<void>.value();

    final future = () async {
      try {
        await driver.upgradeToVideo();
        if (!ref.mounted || _activeCallId != callId) return;
        state = state.copyWith(
          mediaType: CallMediaType.video,
          hasLocalVideo: true,
          isCameraOff: false,
          isFrontCamera: true,
          isSpeakerOn: true,
          videoUpgradePendingOutgoing: false,
          videoUpgradeIncomingRequest: false,
        );
        unawaited(
          ref.read(callNativeBridgeProvider).enterActiveCallMode(
                peerName: state.peer?.displayName ?? 'VoidChat call',
                mediaType: 'video',
              ),
        );
        if (sendOffer) {
          final offer = await driver.createOffer();
          if (!ref.mounted || _activeCallId != callId) return;
          ref.read(wsClientProvider).sendCallOffer(
                callId: callId,
                sdp: offer.sdp,
                sdpType: offer.type,
              );
        }
      } catch (_) {
        if (ref.mounted) {
          state = state.copyWith(
            videoUpgradePendingOutgoing: false,
            videoUpgradeIncomingRequest: false,
          );
        }
      }
    }();
    _pendingUpgradeFuture = future.whenComplete(() {
      if (_pendingUpgradeFuture == future) {
        _pendingUpgradeFuture = null;
      }
    });
    return future;
  }

  Future<void> _adoptConferencePromotion(
    WsCallPromotedToConferenceEvent event,
  ) async {
    final priorMedia = state.mediaType;
    final targetMedia = event.mediaType == 'video'
        ? CallMediaType.video
        : priorMedia;
    final priorElapsed = state.elapsed;
    final priorMuted = state.isMuted;
    final priorCameraOff = state.isCameraOff;

    _ringTimeoutTimer?.cancel();
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _endedTimer?.cancel();
    _pendingAutoAccept = false;
    _remoteDescriptionSet = false;
    _bufferedRemoteIce.clear();
    _activeCallId = null;

    final driver = _driver;
    _driver = null;
    await driver?.dispose();

    unawaited(ref.read(callNativeBridgeProvider).stopRingback());

    if (!ref.mounted) return;
    state = const CallState();

    await ref.read(groupCallControllerProvider.notifier).adoptPromotedConference(
          callId: event.callId,
          conversationId: event.conversationId,
          groupTitle: 'Conference Call',
          mediaType: targetMedia,
          participants: event.participants,
          initialElapsed: priorElapsed,
          initialMuted: priorMuted,
          initialCameraOff: priorCameraOff,
        );
  }

  void _handleIncomingInvite(WsCallIncomingEvent event) {
    if (state.isActive && _activeCallId != event.callId) {
      ref.read(wsClientProvider).sendCallDecline(
            callId: event.callId,
            reason: 'busy',
          );
      return;
    }

    _endedTimer?.cancel();
    _activeCallId = event.callId;
    _remoteDescriptionSet = false;
    _bufferedRemoteIce.clear();

    final mediaType = event.mediaType == 'video'
        ? CallMediaType.video
        : CallMediaType.audio;

    state = CallState(
      phase: CallPhase.incomingRinging,
      mediaType: mediaType,
      callId: event.callId,
      conversationId: event.conversationId,
      peer: CallPeer.fromCaller(event.caller),
      isOutgoing: false,
      isSpeakerOn: mediaType == CallMediaType.video,
      hasLocalVideo: mediaType == CallMediaType.video,
    );

    _startRingTimeout(event.callId);

    if (_pendingAutoAccept) {
      _pendingAutoAccept = false;
      unawaited(acceptCall());
    }
  }

  Future<void> _handleRemoteAccepted(String callId) async {
    _ringTimeoutTimer?.cancel();
    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(bridge.stopRingback());
    unawaited(
      bridge.enterActiveCallMode(
        peerName: state.peer?.displayName ?? 'VoidChat call',
        mediaType: state.isVideo ? 'video' : 'audio',
      ),
    );
    state = state.copyWith(phase: CallPhase.connecting);

    await _prepareDriver(callId: callId, mediaType: state.mediaType);
    if (!ref.mounted || _activeCallId != callId) return;

    final driver = _driver;
    if (driver == null) return;
    try {
      final offer = await driver.createOffer();
      if (!ref.mounted || _activeCallId != callId) return;
      ref.read(wsClientProvider).sendCallOffer(
            callId: callId,
            sdp: offer.sdp,
            sdpType: offer.type,
          );
    } catch (_) {
      await endCall(reason: 'failed');
    }
  }

  Future<void> _handleRemoteOffer(WsCallOfferEvent event) async {
    final pendingUpgrade = _pendingUpgradeFuture;
    if (pendingUpgrade != null) {
      await pendingUpgrade;
    }
    if (_driver == null) {
      await _prepareDriver(callId: event.callId, mediaType: state.mediaType);
    }
    final driver = _driver;
    if (driver == null || !ref.mounted || _activeCallId != event.callId) return;

    try {
      await driver.setRemoteDescription(
        CallSessionDescription(sdp: event.sdp, type: event.sdpType),
      );
      _remoteDescriptionSet = true;
      await _drainBufferedIce(driver);

      final answer = await driver.createAnswer();
      if (!ref.mounted || _activeCallId != event.callId) return;
      ref.read(wsClientProvider).sendCallAnswer(
            callId: event.callId,
            sdp: answer.sdp,
            sdpType: answer.type,
          );
    } catch (_) {
      await endCall(reason: 'failed');
    }
  }

  Future<void> _handleRemoteAnswer(WsCallAnswerEvent event) async {
    final driver = _driver;
    if (driver == null || !ref.mounted || _activeCallId != event.callId) return;
    try {
      await driver.setRemoteDescription(
        CallSessionDescription(sdp: event.sdp, type: event.sdpType),
      );
      _remoteDescriptionSet = true;
      await _drainBufferedIce(driver);
    } catch (_) {
      await endCall(reason: 'failed');
    }
  }

  Future<void> _handleRemoteIce(WsCallIceEvent event) async {
    final candidate = CallIceCandidateData(
      candidate: event.candidate,
      sdpMid: event.sdpMid,
      sdpMLineIndex: event.sdpMLineIndex,
    );
    final driver = _driver;
    if (driver == null || !_remoteDescriptionSet) {
      _bufferedRemoteIce.add(candidate);
      return;
    }
    try {
      await driver.addIceCandidate(candidate);
    } catch (_) {}
  }

  Future<void> _drainBufferedIce(WebRtcCallDriver driver) async {
    if (_bufferedRemoteIce.isEmpty) return;
    final pending = List<CallIceCandidateData>.from(_bufferedRemoteIce);
    _bufferedRemoteIce.clear();
    for (final candidate in pending) {
      try {
        await driver.addIceCandidate(candidate);
      } catch (_) {}
    }
  }

  Future<void> _prepareDriver({
    required String callId,
    required CallMediaType mediaType,
  }) async {
    await _driver?.dispose();
    final driver = ref.read(webRtcDriverProvider)();
    _driver = driver;

    List<Map<String, dynamic>> iceServers = const <Map<String, dynamic>>[];
    try {
      iceServers = await ref.read(callIceServersFetcherProvider)();
    } catch (_) {
      // Proceed with empty ICE server list only if fetch fails offline.
    }
    if (!ref.mounted || _activeCallId != callId) {
      await driver.dispose();
      return;
    }

    try {
      await driver.initialize(
        iceServers: iceServers,
        mediaType: mediaType,
        onLocalIceCandidate: (candidate) {
          if (_activeCallId != callId) return;
          ref.read(wsClientProvider).sendCallIce(
                callId: callId,
                candidate: candidate.candidate,
                sdpMid: candidate.sdpMid,
                sdpMLineIndex: candidate.sdpMLineIndex,
              );
        },
        onRemoteStream: (hasVideo) {
          if (!ref.mounted || _activeCallId != callId) return;
          state = state.copyWith(hasRemoteVideo: hasVideo);
        },
        onConnectionState: (connected) {
          if (!ref.mounted || _activeCallId != callId) return;
          if (connected) {
            _markConnected(driver);
          } else if (state.phase == CallPhase.connected) {
            unawaited(endCall(reason: 'disconnected'));
          }
        },
      );
    } catch (_) {
      await endCall(reason: 'media_error');
    }
  }

  void _markConnected(WebRtcCallDriver driver) {
    if (state.phase == CallPhase.connected) return;
    _ringTimeoutTimer?.cancel();
    state = state.copyWith(
      phase: CallPhase.connected,
      elapsed: Duration.zero,
    );
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || state.phase != CallPhase.connected) return;
      state = state.copyWith(elapsed: state.elapsed + const Duration(seconds: 1));
    });
    unawaited(() async {
      final route = await driver.detectConnectionRoute();
      if (route != null && ref.mounted && state.phase == CallPhase.connected) {
        state = state.copyWith(connectionRoute: route);
      }
    }());
  }

  void _startRingTimeout(String callId) {
    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = Timer(const Duration(seconds: 45), () {
      if (_activeCallId == callId &&
          (state.phase == CallPhase.outgoingRinging ||
              state.phase == CallPhase.incomingRinging)) {
        unawaited(endCall(reason: 'timeout'));
      }
    });
  }

  Future<void> _finishCall({required String reason}) async {
    _ringTimeoutTimer?.cancel();
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _pendingAutoAccept = false;
    _remoteDescriptionSet = false;
    _bufferedRemoteIce.clear();
    _activeCallId = null;

    final driver = _driver;
    _driver = null;
    await driver?.dispose();

    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(bridge.stopRingback());
    unawaited(bridge.exitActiveCallMode());

    if (!ref.mounted) return;
    state = state.copyWith(
      phase: CallPhase.ended,
      endReason: reason,
    );

    _endedTimer?.cancel();
    _endedTimer = Timer(_endedDismissDelay, () {
      if (ref.mounted && state.phase == CallPhase.ended) {
        state = const CallState();
      }
    });
  }
}
