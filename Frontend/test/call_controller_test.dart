import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/core/calls/call_bridge.dart';
import 'package:voidchat/core/calls/webrtc_call_service.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/network/ws_client.dart';

class FakeWsClient extends WsClient {
  FakeWsClient() : super(tokenProvider: () async => 'test-token');

  final StreamController<WsServerEvent> _mockEvents =
      StreamController<WsServerEvent>.broadcast();
  final List<Map<String, dynamic>> sentFrames = <Map<String, dynamic>>[];

  @override
  bool get isConnected => true;

  @override
  Stream<WsServerEvent> get events => _mockEvents.stream;

  void emit(WsServerEvent event) => _mockEvents.add(event);

  @override
  bool sendCallInvite({
    required String callId,
    required String targetUserId,
    required String mediaType,
    String? conversationId,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.invite',
      'callId': callId,
      'targetUserId': targetUserId,
      'mediaType': mediaType,
      'conversationId': conversationId,
    });
    return true;
  }

  @override
  bool sendCallAccept({required String callId}) {
    sentFrames.add(<String, dynamic>{'type': 'call.accept', 'callId': callId});
    return true;
  }

  @override
  bool sendCallDecline({required String callId, String? reason}) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.decline',
      'callId': callId,
      'reason': reason,
    });
    return true;
  }

  @override
  bool sendCallEnd({required String callId, String? reason}) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.end',
      'callId': callId,
      'reason': reason,
    });
    return true;
  }

  @override
  bool sendCallOffer({
    required String callId,
    required String sdp,
    String sdpType = 'offer',
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.offer',
      'callId': callId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
    return true;
  }

  @override
  bool sendCallAnswer({
    required String callId,
    required String sdp,
    String sdpType = 'answer',
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.answer',
      'callId': callId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
    return true;
  }

  @override
  bool sendCallIce({
    required String callId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.ice',
      'callId': callId,
      'candidate': candidate,
      'sdpMid': sdpMid,
      'sdpMLineIndex': sdpMLineIndex,
    });
    return true;
  }

  @override
  Future<void> dispose() async {
    await _mockEvents.close();
  }
}

class FakeWebRtcDriver implements WebRtcCallDriver {
  void Function(CallIceCandidateData)? onIce;
  void Function(bool)? onRemoteStream;
  void Function(bool)? onConnState;

  bool initialized = false;
  bool disposed = false;
  bool muted = false;
  bool speakerOn = false;
  bool cameraOff = false;
  bool frontCamera = true;
  CallSessionDescription? lastRemoteDescription;
  final List<CallIceCandidateData> addedCandidates = <CallIceCandidateData>[];

  @override
  RTCVideoRenderer? get localRenderer => null;

  @override
  RTCVideoRenderer? get remoteRenderer => null;

  @override
  Future<void> initialize({
    required List<Map<String, dynamic>> iceServers,
    required CallMediaType mediaType,
    required void Function(CallIceCandidateData candidate) onLocalIceCandidate,
    required void Function(bool hasVideo) onRemoteStream,
    required void Function(bool connected) onConnectionState,
  }) async {
    initialized = true;
    onIce = onLocalIceCandidate;
    this.onRemoteStream = onRemoteStream;
    onConnState = onConnectionState;
  }

  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(sdp: 'v=0-offer', type: 'offer');

  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(sdp: 'v=0-answer', type: 'answer');

  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {
    lastRemoteDescription = description;
  }

  @override
  Future<void> addIceCandidate(CallIceCandidateData candidate) async {
    addedCandidates.add(candidate);
  }

  @override
  Future<void> setMuted(bool muted) async {
    this.muted = muted;
  }

  @override
  Future<void> setSpeakerOn(bool speakerOn) async {
    this.speakerOn = speakerOn;
  }

  @override
  Future<void> setCameraOff(bool cameraOff) async {
    this.cameraOff = cameraOff;
  }

  @override
  Future<void> upgradeToVideo() async {}

  @override
  Future<bool> switchCamera() async {
    frontCamera = !frontCamera;
    return frontCamera;
  }

  @override
  Future<String?> detectConnectionRoute() async => 'ULTRA HD · P2P';

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

ProviderContainer _makeContainer({
  required FakeWsClient ws,
  required FakeWebRtcDriver driver,
}) {
  return ProviderContainer(
    overrides: [
      keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
      wsClientProvider.overrideWithValue(ws),
      callNativeBridgeProvider.overrideWithValue(
        VoidCallNativeBridge(enabledOverride: false),
      ),
      webRtcDriverProvider.overrideWithValue(() => driver),
      callIceServersFetcherProvider.overrideWithValue(
        () async => const <Map<String, dynamic>>[
          <String, dynamic>{
            'urls': <String>['stun:82.41.67.10:3478'],
          },
        ],
      ),
    ],
  );
}

void main() {
  test('Outgoing video call lifecycle: invite -> ringing -> accept -> offer/answer/ICE -> connected -> toggles -> end',
      () async {
    final ws = FakeWsClient();
    final driver = FakeWebRtcDriver();
    final container = _makeContainer(ws: ws, driver: driver);
    addTearDown(container.dispose);

    final notifier = container.read(callControllerProvider.notifier);
    await notifier.startCall(
      peer: const CallPeer(
        id: 'u_bob',
        username: 'bob',
        displayName: 'Bob',
      ),
      mediaType: CallMediaType.video,
      conversationId: 'c_1',
    );

    final invitedState = container.read(callControllerProvider);
    expect(invitedState.phase, equals(CallPhase.outgoingRinging));
    final callId = invitedState.callId!;
    expect(ws.sentFrames.first['type'], equals('call.invite'));
    expect(ws.sentFrames.first['mediaType'], equals('video'));

    ws.emit(WsCallRingingEvent(callId: callId, calleeOnline: true));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(callControllerProvider).calleeOnline, isTrue);

    ws.emit(
      WsCallAcceptedEvent(
        callId: callId,
        acceptedByUserId: 'u_bob',
        acceptedByDeviceId: 'd_bob',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(driver.initialized, isTrue);
    expect(ws.sentFrames.any((f) => f['type'] == 'call.offer'), isTrue);

    // Emit remote ICE BEFORE answer arrives -> must buffer until setRemoteDescription.
    ws.emit(
      WsCallIceEvent(
        callId: callId,
        fromUserId: 'u_bob',
        candidate: 'cand-1',
        sdpMid: '0',
        sdpMLineIndex: 0,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(driver.addedCandidates, isEmpty);

    ws.emit(
      WsCallAnswerEvent(
        callId: callId,
        fromUserId: 'u_bob',
        sdp: 'v=0-answer',
        sdpType: 'answer',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(driver.lastRemoteDescription?.sdp, equals('v=0-answer'));
    expect(driver.addedCandidates.length, equals(1));
    expect(driver.addedCandidates.first.candidate, equals('cand-1'));

    driver.onConnState?.call(true);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(callControllerProvider).phase, equals(CallPhase.connected));

    await notifier.toggleMute();
    expect(driver.muted, isTrue);
    await notifier.toggleCamera();
    expect(driver.cameraOff, isTrue);
    await notifier.toggleSpeaker();
    expect(driver.speakerOn, isFalse);
    await notifier.switchCamera();
    expect(driver.frontCamera, isFalse);

    await notifier.endCall();
    expect(container.read(callControllerProvider).phase, equals(CallPhase.ended));
    expect(driver.disposed, isTrue);
    expect(ws.sentFrames.last['type'], equals('call.end'));
  });

  test('Incoming call accept answers SDP offer and decline sends call.decline',
      () async {
    final ws = FakeWsClient();
    final driver = FakeWebRtcDriver();
    final container = _makeContainer(ws: ws, driver: driver);
    addTearDown(container.dispose);

    final notifier = container.read(callControllerProvider.notifier);
    container.read(callControllerProvider);

    ws.emit(
      const WsCallIncomingEvent(
        callId: 'call_in_1',
        mediaType: 'audio',
        caller: WsCallCaller(
          id: 'u_alice',
          username: 'alice',
          displayName: 'Alice',
        ),
        createdAt: 1000,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(callControllerProvider).phase,
      equals(CallPhase.incomingRinging),
    );

    await notifier.acceptCall();
    expect(ws.sentFrames.any((f) => f['type'] == 'call.accept'), isTrue);

    ws.emit(
      const WsCallOfferEvent(
        callId: 'call_in_1',
        fromUserId: 'u_alice',
        sdp: 'v=0-offer',
        sdpType: 'offer',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ws.sentFrames.any((f) => f['type'] == 'call.answer'), isTrue);

    await notifier.endCall();
    notifier.clearEndedState();
    expect(container.read(callControllerProvider).phase, equals(CallPhase.idle));

    // Second incoming call -> decline.
    ws.emit(
      const WsCallIncomingEvent(
        callId: 'call_in_2',
        mediaType: 'audio',
        caller: WsCallCaller(
          id: 'u_alice',
          username: 'alice',
          displayName: 'Alice',
        ),
        createdAt: 2000,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await notifier.declineCall(reason: 'declined');
    expect(ws.sentFrames.last['type'], equals('call.decline'));
    expect(container.read(callControllerProvider).phase, equals(CallPhase.ended));
  });

  test('Busy/declined server event ends active outgoing call cleanly', () async {
    final ws = FakeWsClient();
    final driver = FakeWebRtcDriver();
    final container = _makeContainer(ws: ws, driver: driver);
    addTearDown(container.dispose);

    final notifier = container.read(callControllerProvider.notifier);
    await notifier.startCall(
      peer: const CallPeer(id: 'u_zoe', username: 'zoe', displayName: 'Zoe'),
      mediaType: CallMediaType.audio,
    );
    final callId = container.read(callControllerProvider).callId!;

    ws.emit(WsCallDeclinedEvent(callId: callId, reason: 'busy'));
    await Future<void>.delayed(Duration.zero);

    final ended = container.read(callControllerProvider);
    expect(ended.phase, equals(CallPhase.ended));
    expect(ended.endReason, equals('busy'));
  });
}
