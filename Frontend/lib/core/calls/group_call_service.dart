import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/providers.dart';
import '../network/ws_client.dart';
import 'webrtc_call_service.dart';

enum GroupCallPhase {
  idle,
  ringing,
  connecting,
  connected,
  ended,
}

@immutable
class GroupCallBannerInfo {
  const GroupCallBannerInfo({
    required this.callId,
    required this.conversationId,
    required this.groupTitle,
    required this.mediaType,
    required this.participantCount,
  });

  final String callId;
  final String conversationId;
  final String groupTitle;
  final CallMediaType mediaType;
  final int participantCount;
}

@immutable
class GroupCallState {
  const GroupCallState({
    this.phase = GroupCallPhase.idle,
    this.callId,
    this.conversationId,
    this.groupTitle = '',
    this.mediaType = CallMediaType.audio,
    this.startedBy,
    this.participants = const <WsGroupCallParticipant>[],
    this.remoteVideoActive = const <String, bool>{},
    this.activeCallsByConversation = const <String, GroupCallBannerInfo>{},
    this.isMuted = false,
    this.isSpeakerOn = false,
    this.isCameraOff = false,
    this.isFrontCamera = true,
    this.hasLocalVideo = false,
    this.elapsed = Duration.zero,
    this.endReason,
  });

  final GroupCallPhase phase;
  final String? callId;
  final String? conversationId;
  final String groupTitle;
  final CallMediaType mediaType;
  final WsCallCaller? startedBy;
  final List<WsGroupCallParticipant> participants;
  final Map<String, bool> remoteVideoActive;
  final Map<String, GroupCallBannerInfo> activeCallsByConversation;
  final bool isMuted;
  final bool isSpeakerOn;
  final bool isCameraOff;
  final bool isFrontCamera;
  final bool hasLocalVideo;
  final Duration elapsed;
  final String? endReason;

  bool get isActive =>
      phase != GroupCallPhase.idle && phase != GroupCallPhase.ended;
  bool get isVideo => mediaType == CallMediaType.video;

  GroupCallState copyWith({
    GroupCallPhase? phase,
    String? callId,
    String? conversationId,
    String? groupTitle,
    CallMediaType? mediaType,
    WsCallCaller? startedBy,
    List<WsGroupCallParticipant>? participants,
    Map<String, bool>? remoteVideoActive,
    Map<String, GroupCallBannerInfo>? activeCallsByConversation,
    bool? isMuted,
    bool? isSpeakerOn,
    bool? isCameraOff,
    bool? isFrontCamera,
    bool? hasLocalVideo,
    Duration? elapsed,
    String? endReason,
    bool clearCall = false,
    bool clearEndReason = false,
  }) {
    return GroupCallState(
      phase: phase ?? this.phase,
      callId: clearCall ? null : (callId ?? this.callId),
      conversationId:
          clearCall ? null : (conversationId ?? this.conversationId),
      groupTitle: clearCall ? '' : (groupTitle ?? this.groupTitle),
      mediaType: mediaType ?? this.mediaType,
      startedBy: clearCall ? null : (startedBy ?? this.startedBy),
      participants: clearCall
          ? const <WsGroupCallParticipant>[]
          : (participants ?? this.participants),
      remoteVideoActive: clearCall
          ? const <String, bool>{}
          : (remoteVideoActive ?? this.remoteVideoActive),
      activeCallsByConversation:
          activeCallsByConversation ?? this.activeCallsByConversation,
      isMuted: isMuted ?? this.isMuted,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isFrontCamera: isFrontCamera ?? this.isFrontCamera,
      hasLocalVideo: clearCall ? false : (hasLocalVideo ?? this.hasLocalVideo),
      elapsed: clearCall ? Duration.zero : (elapsed ?? this.elapsed),
      endReason: clearEndReason ? null : (endReason ?? this.endReason),
    );
  }
}

/// Pure WebRTC mesh controller for group voice and video calls.
///
/// Opens ONE shared local [MediaStream] and [RTCVideoRenderer] per room session
/// so Android Camera2/microphone are never opened multiple times in 3+ party calls.
/// Uses deterministic user-ID comparison (`selfId.compareTo(peerId) > 0`) to
/// eliminate SDP offer glare.
class GroupCallController extends Notifier<GroupCallState> {
  static const Duration _endedDismissDelay = Duration(milliseconds: 1400);

  StreamSubscription<WsServerEvent>? _wsSub;
  StreamSubscription<void>? _endActiveSub;
  Timer? _elapsedTimer;
  Timer? _endedTimer;

  final Map<String, WebRtcCallDriver> _peerDrivers =
      <String, WebRtcCallDriver>{};
  final Set<String> _remoteDescSet = <String>{};
  final Map<String, List<CallIceCandidateData>> _bufferedIce =
      <String, List<CallIceCandidateData>>{};
  final Map<String, List<WsGroupCallOfferEvent>> _earlyOffersByCallId =
      <String, List<WsGroupCallOfferEvent>>{};
  final Map<String, List<WsGroupCallIceEvent>> _earlyIceByCallId =
      <String, List<WsGroupCallIceEvent>>{};

  MediaStream? _sharedLocalStream;
  RTCVideoRenderer? _sharedLocalRenderer;
  WebRtcCallDriver? _spareDriver;

  String? _activeCallId;
  bool _joined = false;
  List<Map<String, dynamic>> _cachedIceServers = const <Map<String, dynamic>>[];

  RTCVideoRenderer? get localRenderer {
    if (_sharedLocalRenderer != null) return _sharedLocalRenderer;
    for (final driver in _peerDrivers.values) {
      if (driver.localRenderer != null) return driver.localRenderer;
    }
    return null;
  }

  RTCVideoRenderer? remoteRendererFor(String peerUserId) =>
      _peerDrivers[peerUserId]?.remoteRenderer;

  @override
  GroupCallState build() {
    final ws = ref.watch(wsClientProvider);
    final bridge = ref.watch(callNativeBridgeProvider);

    _wsSub?.cancel();
    _wsSub = ws.events.listen(_onWsEvent);

    _endActiveSub?.cancel();
    _endActiveSub = bridge.endActiveCallRequests.listen((_) {
      if (state.isActive && _joined) {
        unawaited(leaveGroupCall());
      }
    });

    ref.onDispose(() {
      _wsSub?.cancel();
      _endActiveSub?.cancel();
      _elapsedTimer?.cancel();
      _endedTimer?.cancel();
      unawaited(_disposeAllMedia());
    });

    return const GroupCallState();
  }

  /// Displays an incoming group ring handed off from the native bridge.
  void showIncomingGroupRing(WsGroupCallRingEvent event) {
    _handleRing(event);
  }

  /// Seamlessly adopts a 1:1 call promoted mid-call to a conference room.
  Future<void> adoptPromotedConference({
    required String callId,
    required String conversationId,
    required String groupTitle,
    required CallMediaType mediaType,
    required List<WsGroupCallParticipant> participants,
    Duration initialElapsed = Duration.zero,
    bool initialMuted = false,
    bool initialCameraOff = false,
  }) async {
    _endedTimer?.cancel();
    _activeCallId = callId;
    _joined = true;

    final banners =
        Map<String, GroupCallBannerInfo>.from(state.activeCallsByConversation);
    banners[conversationId] = GroupCallBannerInfo(
      callId: callId,
      conversationId: conversationId,
      groupTitle: groupTitle,
      mediaType: mediaType,
      participantCount: participants.length,
    );

    state = state.copyWith(
      phase: GroupCallPhase.connected,
      callId: callId,
      conversationId: conversationId,
      groupTitle: groupTitle,
      mediaType: mediaType,
      participants: participants,
      activeCallsByConversation: banners,
      isMuted: initialMuted,
      isCameraOff: initialCameraOff,
      isSpeakerOn: mediaType == CallMediaType.video,
      elapsed: initialElapsed,
      clearEndReason: true,
    );

    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(
      bridge.enterActiveCallMode(
        peerName: groupTitle,
        mediaType: mediaType == CallMediaType.video ? 'video' : 'audio',
      ),
    );

    _startElapsedTimerIfNeeded();
    await _ensureSharedLocalMedia(mediaType);
    _applyInitialMediaFlags(
      muted: initialMuted,
      cameraOff: initialCameraOff,
    );
    await _ensureIceServers();

    final selfId = ref.read(authStateProvider).session?.userId ?? '';
    for (final participant in participants) {
      if (participant.userId == selfId) continue;
      if (!_peerDrivers.containsKey(participant.userId)) {
        final shouldOffer = selfId.compareTo(participant.userId) > 0;
        await _createPeerConnection(
          callId: callId,
          peerUserId: participant.userId,
          mediaType: mediaType,
          sendOffer: shouldOffer,
        );
      }
    }

    await _drainEarlySignals(callId);
  }

  void _applyInitialMediaFlags({
    required bool muted,
    required bool cameraOff,
  }) {
    final stream = _sharedLocalStream;
    if (stream == null) return;
    if (muted) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = false;
      }
    }
    if (cameraOff) {
      for (final track in stream.getVideoTracks()) {
        track.enabled = false;
      }
      if (ref.mounted) {
        state = state.copyWith(hasLocalVideo: false);
      }
    }
  }

  /// Invites an additional participant into the active group/conference call.
  void inviteParticipant(String targetUserId) {
    final callId = _activeCallId ?? state.callId;
    if (callId == null || !state.isActive) return;
    ref.read(wsClientProvider).sendCallAddParticipant(
          callId: callId,
          targetUserId: targetUserId,
        );
  }

  Future<void> startGroupCall({
    required String conversationId,
    required String groupTitle,
    required CallMediaType mediaType,
  }) async {
    if (state.isActive) return;
    _endedTimer?.cancel();
    _joined = true;

    state = state.copyWith(
      phase: GroupCallPhase.connecting,
      conversationId: conversationId,
      groupTitle: groupTitle,
      mediaType: mediaType,
      isSpeakerOn: mediaType == CallMediaType.video,
      isCameraOff: false,
      isFrontCamera: true,
      isMuted: false,
      clearEndReason: true,
    );

    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(
      bridge.enterActiveCallMode(
        peerName: groupTitle,
        mediaType: mediaType == CallMediaType.video ? 'video' : 'audio',
      ),
    );

    await _ensureSharedLocalMedia(mediaType);

    final ws = ref.read(wsClientProvider);
    if (!ws.isConnected) {
      await ws.connect();
    }
    await _ensureIceServers();
    ws.sendGroupCallStart(
      conversationId: conversationId,
      mediaType: mediaType == CallMediaType.video ? 'video' : 'audio',
    );
  }

  Future<void> joinGroupCall({
    required String callId,
    required String conversationId,
    required String groupTitle,
    required CallMediaType mediaType,
  }) async {
    _endedTimer?.cancel();
    _activeCallId = callId;
    _joined = true;

    state = state.copyWith(
      phase: GroupCallPhase.connecting,
      callId: callId,
      conversationId: conversationId,
      groupTitle: groupTitle,
      mediaType: mediaType,
      isSpeakerOn: mediaType == CallMediaType.video,
      isCameraOff: false,
      isFrontCamera: true,
      isMuted: false,
      clearEndReason: true,
    );

    final bridge = ref.read(callNativeBridgeProvider);
    unawaited(bridge.dismissIncomingCall(callId: callId));
    unawaited(
      bridge.enterActiveCallMode(
        peerName: groupTitle,
        mediaType: mediaType == CallMediaType.video ? 'video' : 'audio',
      ),
    );

    await _ensureSharedLocalMedia(mediaType);
    await _drainEarlySignals(callId);

    final ws = ref.read(wsClientProvider);
    if (!ws.isConnected) {
      await ws.connect();
    }
    await _ensureIceServers();
    ws.sendGroupCallJoin(callId: callId);
  }

  void declineGroupRing() {
    final callId = state.callId;
    if (callId != null) {
      unawaited(
        ref.read(callNativeBridgeProvider).dismissIncomingCall(callId: callId),
      );
    }
    _activeCallId = null;
    _joined = false;
    state = state.copyWith(phase: GroupCallPhase.idle, clearCall: true);
  }

  Future<void> leaveGroupCall({String reason = 'left'}) async {
    final callId = _activeCallId ?? state.callId;
    if (callId != null && _joined) {
      ref.read(wsClientProvider).sendGroupCallLeave(callId: callId);
    }
    await _finishRoom(reason: reason);
  }

  Future<void> toggleMute() async {
    final next = !state.isMuted;
    final stream = _sharedLocalStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = !next;
      }
    } else {
      for (final driver in _peerDrivers.values) {
        await driver.setMuted(next);
      }
    }
    if (ref.mounted) {
      state = state.copyWith(isMuted: next);
    }
  }

  Future<void> toggleSpeaker() async {
    final next = !state.isSpeakerOn;
    if (_sharedLocalStream != null) {
      try {
        await Helper.setSpeakerphoneOn(next);
      } catch (_) {}
    } else {
      for (final driver in _peerDrivers.values) {
        await driver.setSpeakerOn(next);
      }
    }
    if (ref.mounted) {
      state = state.copyWith(isSpeakerOn: next);
    }
  }

  Future<void> toggleCamera() async {
    if (!state.isVideo) return;
    final next = !state.isCameraOff;
    final stream = _sharedLocalStream;
    if (stream != null) {
      for (final track in stream.getVideoTracks()) {
        track.enabled = !next;
      }
    } else {
      for (final driver in _peerDrivers.values) {
        await driver.setCameraOff(next);
      }
    }
    if (ref.mounted) {
      state = state.copyWith(
        isCameraOff: next,
        hasLocalVideo: !next && (_sharedLocalStream?.getVideoTracks().isNotEmpty ?? false),
      );
    }
  }

  Future<void> switchCamera() async {
    if (!state.isVideo) return;
    final stream = _sharedLocalStream;
    if (stream != null) {
      final videoTracks = stream.getVideoTracks();
      if (videoTracks.isEmpty) return;
      final switched = await Helper.switchCamera(videoTracks.first);
      if (switched && ref.mounted) {
        state = state.copyWith(isFrontCamera: !state.isFrontCamera);
      }
      return;
    }

    if (_peerDrivers.isEmpty) return;
    final front = await _peerDrivers.values.first.switchCamera();
    if (ref.mounted) {
      state = state.copyWith(isFrontCamera: front);
    }
  }

  Future<void> _ensureSharedLocalMedia(CallMediaType mediaType) async {
    if (_sharedLocalStream != null) return;
    final probe = _takeOrCreateDriver();
    if (probe is! DefaultWebRtcCallDriver) {
      // Keep fake test driver for the first peer connection so unit tests
      // observe its lifecycle without opening real hardware.
      _spareDriver = probe;
      return;
    }
    _spareDriver = probe;

    try {
      final stream = await DefaultWebRtcCallDriver.openLocalMediaStream(mediaType);
      if (!ref.mounted || !_joined) {
        for (final t in stream.getTracks()) {
          await t.stop();
        }
        await stream.dispose();
        return;
      }
      final renderer = RTCVideoRenderer();
      await renderer.initialize();
      renderer.srcObject = stream;
      _sharedLocalStream = stream;
      _sharedLocalRenderer = renderer;

      await Helper.setSpeakerphoneOn(mediaType == CallMediaType.video);

      if (ref.mounted) {
        state = state.copyWith(
          hasLocalVideo:
              mediaType == CallMediaType.video && stream.getVideoTracks().isNotEmpty,
        );
      }
    } catch (_) {
      // Media failure leaves user connected without local tracks.
    }
  }

  WebRtcCallDriver _takeOrCreateDriver() {
    final spare = _spareDriver;
    if (spare != null) {
      _spareDriver = null;
      return spare;
    }
    return ref.read(webRtcDriverProvider)();
  }

  void _onWsEvent(WsServerEvent event) {
    switch (event) {
      case WsGroupCallRingEvent():
        _handleRing(event);
      case WsGroupCallParticipantsEvent():
        unawaited(_handleParticipants(event));
      case WsGroupCallOfferEvent():
        unawaited(_handleOffer(event));
      case WsGroupCallAnswerEvent():
        unawaited(_handleAnswer(event));
      case WsGroupCallIceEvent():
        unawaited(_handleIce(event));
      case WsGroupCallEndedEvent():
        _handleEnded(event);
      default:
        break;
    }
  }

  void _handleRing(WsGroupCallRingEvent event) {
    final mediaType = event.mediaType == 'video'
        ? CallMediaType.video
        : CallMediaType.audio;
    final banners =
        Map<String, GroupCallBannerInfo>.from(state.activeCallsByConversation);
    banners[event.conversationId] = GroupCallBannerInfo(
      callId: event.callId,
      conversationId: event.conversationId,
      groupTitle: event.groupTitle,
      mediaType: mediaType,
      participantCount: event.participants.length,
    );

    if (state.isActive && _joined) {
      state = state.copyWith(activeCallsByConversation: banners);
      return;
    }

    _activeCallId = event.callId;
    state = state.copyWith(
      phase: GroupCallPhase.ringing,
      callId: event.callId,
      conversationId: event.conversationId,
      groupTitle: event.groupTitle,
      mediaType: mediaType,
      startedBy: event.startedBy,
      participants: event.participants,
      activeCallsByConversation: banners,
      isSpeakerOn: mediaType == CallMediaType.video,
      clearEndReason: true,
    );
  }

  Future<void> _handleParticipants(WsGroupCallParticipantsEvent event) async {
    final mediaType = event.mediaType == 'video'
        ? CallMediaType.video
        : CallMediaType.audio;
    final banners =
        Map<String, GroupCallBannerInfo>.from(state.activeCallsByConversation);
    banners[event.conversationId] = GroupCallBannerInfo(
      callId: event.callId,
      conversationId: event.conversationId,
      groupTitle: state.conversationId == event.conversationId &&
              state.groupTitle.isNotEmpty
          ? state.groupTitle
          : (banners[event.conversationId]?.groupTitle ?? 'Group call'),
      mediaType: mediaType,
      participantCount: event.participants.length,
    );

    final matchesActive =
        event.callId == _activeCallId ||
        (_joined &&
            _activeCallId == null &&
            event.conversationId == state.conversationId);

    if (!matchesActive) {
      state = state.copyWith(activeCallsByConversation: banners);
      return;
    }

    _activeCallId = event.callId;
    final selfId = ref.read(authStateProvider).session?.userId ?? '';

    final activePeerIds = event.participants
        .map((p) => p.userId)
        .where((id) => id != selfId)
        .toSet();

    final removedPeers = _peerDrivers.keys
        .where((id) => !activePeerIds.contains(id))
        .toList(growable: false);
    for (final peerId in removedPeers) {
      final driver = _peerDrivers.remove(peerId);
      _remoteDescSet.remove(peerId);
      _bufferedIce.remove(peerId);
      await driver?.dispose();
    }

    final videoMap = Map<String, bool>.from(state.remoteVideoActive)
      ..removeWhere((id, _) => !activePeerIds.contains(id));

    state = state.copyWith(
      callId: event.callId,
      conversationId: event.conversationId,
      mediaType: mediaType,
      participants: event.participants,
      remoteVideoActive: videoMap,
      activeCallsByConversation: banners,
      phase: _joined ? GroupCallPhase.connected : state.phase,
    );

    if (_joined) {
      _startElapsedTimerIfNeeded();
      await _ensureIceServers();
      for (final peerId in activePeerIds) {
        if (!_peerDrivers.containsKey(peerId)) {
          final shouldOffer = selfId.compareTo(peerId) > 0;
          await _createPeerConnection(
            callId: event.callId,
            peerUserId: peerId,
            mediaType: mediaType,
            sendOffer: shouldOffer,
          );
        }
      }
    }
  }

  Future<void> _createPeerConnection({
    required String callId,
    required String peerUserId,
    required CallMediaType mediaType,
    required bool sendOffer,
  }) async {
    final driver = _takeOrCreateDriver();
    _peerDrivers[peerUserId] = driver;

    void onIce(CallIceCandidateData candidate) {
      if (_activeCallId != callId) return;
      ref.read(wsClientProvider).sendGroupCallIce(
            callId: callId,
            targetUserId: peerUserId,
            candidate: candidate.candidate,
            sdpMid: candidate.sdpMid,
            sdpMLineIndex: candidate.sdpMLineIndex,
          );
    }

    void onRemote(bool hasVideo) {
      if (!ref.mounted || _activeCallId != callId) return;
      final nextMap = Map<String, bool>.from(state.remoteVideoActive);
      nextMap[peerUserId] = hasVideo;
      state = state.copyWith(remoteVideoActive: nextMap);
    }

    void onConn(bool connected) {
      if (!ref.mounted || _activeCallId != callId) return;
      if (connected && state.phase != GroupCallPhase.connected) {
        state = state.copyWith(phase: GroupCallPhase.connected);
        _startElapsedTimerIfNeeded();
      }
    }

    try {
      final sharedStream = _sharedLocalStream;
      if (driver is DefaultWebRtcCallDriver && sharedStream != null) {
        await driver.initializeWithSharedStream(
          iceServers: _cachedIceServers,
          sharedLocalStream: sharedStream,
          onLocalIceCandidate: onIce,
          onRemoteStream: onRemote,
          onConnectionState: onConn,
        );
      } else {
        await driver.initialize(
          iceServers: _cachedIceServers,
          mediaType: mediaType,
          onLocalIceCandidate: onIce,
          onRemoteStream: onRemote,
          onConnectionState: onConn,
        );
        if (state.isMuted) await driver.setMuted(true);
        await driver.setSpeakerOn(state.isSpeakerOn);
        if (state.isCameraOff) await driver.setCameraOff(true);
      }

      if (sendOffer && ref.mounted && _activeCallId == callId) {
        final offer = await driver.createOffer();
        if (!ref.mounted || _activeCallId != callId) return;
        ref.read(wsClientProvider).sendGroupCallOffer(
              callId: callId,
              targetUserId: peerUserId,
              sdp: offer.sdp,
              sdpType: offer.type,
            );
      }
    } catch (_) {
      final stale = _peerDrivers.remove(peerUserId);
      await stale?.dispose();
    }
  }

  Future<void> _handleOffer(WsGroupCallOfferEvent event) async {
    if (!_joined || event.callId != _activeCallId) {
      final list = _earlyOffersByCallId.putIfAbsent(
        event.callId,
        () => <WsGroupCallOfferEvent>[],
      );
      if (list.length < 16) list.add(event);
      return;
    }
    if (!_peerDrivers.containsKey(event.fromUserId)) {
      await _ensureIceServers();
      await _createPeerConnection(
        callId: event.callId,
        peerUserId: event.fromUserId,
        mediaType: state.mediaType,
        sendOffer: false,
      );
    }

    final driver = _peerDrivers[event.fromUserId];
    if (driver == null || !ref.mounted) return;
    try {
      await driver.setRemoteDescription(
        CallSessionDescription(sdp: event.sdp, type: event.sdpType),
      );
      _remoteDescSet.add(event.fromUserId);
      await _drainBufferedIce(event.fromUserId, driver);

      final answer = await driver.createAnswer();
      if (!ref.mounted || _activeCallId != event.callId) return;
      ref.read(wsClientProvider).sendGroupCallAnswer(
            callId: event.callId,
            targetUserId: event.fromUserId,
            sdp: answer.sdp,
            sdpType: answer.type,
          );
    } catch (_) {}
  }

  Future<void> _handleAnswer(WsGroupCallAnswerEvent event) async {
    if (!_joined || event.callId != _activeCallId) return;
    final driver = _peerDrivers[event.fromUserId];
    if (driver == null) return;
    try {
      await driver.setRemoteDescription(
        CallSessionDescription(sdp: event.sdp, type: event.sdpType),
      );
      _remoteDescSet.add(event.fromUserId);
      await _drainBufferedIce(event.fromUserId, driver);
    } catch (_) {}
  }

  Future<void> _handleIce(WsGroupCallIceEvent event) async {
    if (!_joined || event.callId != _activeCallId) {
      final list = _earlyIceByCallId.putIfAbsent(
        event.callId,
        () => <WsGroupCallIceEvent>[],
      );
      if (list.length < 64) list.add(event);
      return;
    }
    final candidate = CallIceCandidateData(
      candidate: event.candidate,
      sdpMid: event.sdpMid,
      sdpMLineIndex: event.sdpMLineIndex,
    );
    final driver = _peerDrivers[event.fromUserId];
    if (driver == null || !_remoteDescSet.contains(event.fromUserId)) {
      _bufferedIce
          .putIfAbsent(event.fromUserId, () => <CallIceCandidateData>[])
          .add(candidate);
      return;
    }
    try {
      await driver.addIceCandidate(candidate);
    } catch (_) {}
  }

  Future<void> _drainBufferedIce(
    String peerUserId,
    WebRtcCallDriver driver,
  ) async {
    final queued = _bufferedIce.remove(peerUserId);
    if (queued == null || queued.isEmpty) return;
    for (final candidate in queued) {
      try {
        await driver.addIceCandidate(candidate);
      } catch (_) {}
    }
  }

  Future<void> _drainEarlySignals(String callId) async {
    final offers = _earlyOffersByCallId.remove(callId);
    if (offers != null) {
      for (final offer in offers) {
        await _handleOffer(offer);
      }
    }
    final ices = _earlyIceByCallId.remove(callId);
    if (ices != null) {
      for (final ice in ices) {
        await _handleIce(ice);
      }
    }
  }

  void _handleEnded(WsGroupCallEndedEvent event) {
    _earlyOffersByCallId.remove(event.callId);
    _earlyIceByCallId.remove(event.callId);
    final banners =
        Map<String, GroupCallBannerInfo>.from(state.activeCallsByConversation)
          ..remove(event.conversationId);
    state = state.copyWith(activeCallsByConversation: banners);
    if (event.callId == _activeCallId) {
      unawaited(_finishRoom(reason: event.reason));
    }
  }

  Future<void> _ensureIceServers() async {
    if (_cachedIceServers.isNotEmpty) return;
    try {
      _cachedIceServers = await ref.read(callIceServersFetcherProvider)();
    } catch (_) {
      _cachedIceServers = const <Map<String, dynamic>>[];
    }
  }

  void _startElapsedTimerIfNeeded() {
    if (_elapsedTimer != null) return;
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || state.phase != GroupCallPhase.connected) return;
      state = state.copyWith(
        elapsed: state.elapsed + const Duration(seconds: 1),
      );
    });
  }

  Future<void> _disposeAllMedia() async {
    final spare = _spareDriver;
    _spareDriver = null;
    await spare?.dispose();

    final drivers = _peerDrivers.values.toList(growable: false);
    _peerDrivers.clear();
    _remoteDescSet.clear();
    _bufferedIce.clear();
    _earlyOffersByCallId.clear();
    _earlyIceByCallId.clear();
    for (final driver in drivers) {
      await driver.dispose();
    }

    final stream = _sharedLocalStream;
    _sharedLocalStream = null;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await stream.dispose();
      } catch (_) {}
    }

    final renderer = _sharedLocalRenderer;
    _sharedLocalRenderer = null;
    if (renderer != null) {
      renderer.srcObject = null;
      try {
        await renderer.dispose();
      } catch (_) {}
    }
  }

  Future<void> _finishRoom({required String reason}) async {
    final callId = _activeCallId;
    _activeCallId = null;
    _joined = false;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _cachedIceServers = const <Map<String, dynamic>>[];

    await _disposeAllMedia();

    final bridge = ref.read(callNativeBridgeProvider);
    if (callId != null) {
      unawaited(bridge.dismissIncomingCall(callId: callId));
    }
    unawaited(bridge.exitActiveCallMode());

    if (!ref.mounted) return;
    state = state.copyWith(
      phase: GroupCallPhase.ended,
      endReason: reason,
      clearCall: true,
    );

    _endedTimer?.cancel();
    _endedTimer = Timer(_endedDismissDelay, () {
      if (ref.mounted && state.phase == GroupCallPhase.ended) {
        state = GroupCallState(
          activeCallsByConversation: state.activeCallsByConversation,
        );
      }
    });
  }
}
