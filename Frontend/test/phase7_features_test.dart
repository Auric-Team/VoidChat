import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/calls/call_bridge.dart';
import 'package:voidchat/core/calls/group_call_service.dart';
import 'package:voidchat/core/calls/webrtc_call_service.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/core/permissions/permission_service.dart';
import 'package:voidchat/features/auth/permissions_onboarding_sheet.dart';
import 'package:voidchat/features/chats/chat_thread_screen.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';

class _Phase7WsClient extends WsClient {
  _Phase7WsClient() : super(tokenProvider: () async => 'test-token');

  final StreamController<WsServerEvent> _events =
      StreamController<WsServerEvent>.broadcast();
  final List<Map<String, dynamic>> sentFrames = <Map<String, dynamic>>[];

  @override
  bool get isConnected => true;

  @override
  Stream<WsServerEvent> get events => _events.stream;

  void emit(WsServerEvent event) => _events.add(event);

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
    });
    return true;
  }

  @override
  bool sendCallVideoUpgradeRequest(String callId) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.video_upgrade_request',
      'callId': callId,
    });
    return true;
  }

  @override
  bool sendCallVideoUpgradeResponse(
    String callId, {
    required bool accepted,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.video_upgrade_response',
      'callId': callId,
      'accepted': accepted,
    });
    return true;
  }

  @override
  bool sendCallAddParticipant({
    required String callId,
    required String targetUserId,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.add_participant',
      'callId': callId,
      'targetUserId': targetUserId,
    });
    return true;
  }

  @override
  bool sendCallEnd({required String callId, String? reason}) {
    sentFrames.add(<String, dynamic>{
      'type': 'call.end',
      'callId': callId,
    });
    return true;
  }

  @override
  Future<void> dispose() async => _events.close();
}

class _Phase7Driver implements WebRtcCallDriver {
  void Function(bool)? onConnState;
  int upgradeCount = 0;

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
    onConnState = onConnectionState;
  }

  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(sdp: 'v=0-offer', type: 'offer');

  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(sdp: 'v=0-answer', type: 'answer');

  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {}

  @override
  Future<void> addIceCandidate(CallIceCandidateData candidate) async {}

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> setSpeakerOn(bool speakerOn) async {}

  @override
  Future<void> setCameraOff(bool cameraOff) async {}

  @override
  Future<void> upgradeToVideo() async {
    upgradeCount++;
  }

  @override
  Future<bool> switchCamera() async => true;

  @override
  Future<String?> detectConnectionRoute() async => 'HD · P2P';

  @override
  Future<void> dispose() async {}
}

void main() {
  test('Voice -> Video upgrade request, decline, accept, and conference promotion',
      () async {
    final ws = _Phase7WsClient();
    final driver = _Phase7Driver();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
        databaseProvider.overrideWithValue(db),
        wsClientProvider.overrideWithValue(ws),
        callNativeBridgeProvider.overrideWithValue(
          VoidCallNativeBridge(enabledOverride: false),
        ),
        webRtcDriverProvider.overrideWithValue(() => driver),
        callIceServersFetcherProvider.overrideWithValue(
          () async => const <Map<String, dynamic>>[],
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    final ctrl = container.read(callControllerProvider.notifier);
    await ctrl.startCall(
      peer: const CallPeer(id: 'u_bob', username: 'bob', displayName: 'Bob'),
      mediaType: CallMediaType.audio,
    );
    final callId = container.read(callControllerProvider).callId!;
    ws.emit(
      WsCallAcceptedEvent(
        callId: callId,
        acceptedByUserId: 'u_bob',
        acceptedByDeviceId: 'd_bob',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    driver.onConnState?.call(true);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(callControllerProvider).phase, CallPhase.connected);

    // Request upgrade -> pendingOutgoing = true.
    ctrl.requestVideoUpgrade();
    expect(
      container.read(callControllerProvider).videoUpgradePendingOutgoing,
      isTrue,
    );
    expect(
      ws.sentFrames.any((f) => f['type'] == 'call.video_upgrade_request'),
      isTrue,
    );

    // Peer declines -> stays audio.
    ws.emit(
      WsCallVideoUpgradeResponseEvent(
        callId: callId,
        fromUserId: 'u_bob',
        accepted: false,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(callControllerProvider).videoUpgradePendingOutgoing,
      isFalse,
    );
    expect(container.read(callControllerProvider).isVideo, isFalse);

    // Incoming upgrade request -> accept switches to video.
    ws.emit(
      WsCallVideoUpgradeRequestEvent(
        callId: callId,
        fromUserId: 'u_bob',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(callControllerProvider).videoUpgradeIncomingRequest,
      isTrue,
    );
    await ctrl.respondVideoUpgrade(true);
    expect(driver.upgradeCount, equals(1));
    expect(container.read(callControllerProvider).isVideo, isTrue);
    expect(
      ws.sentFrames.any(
        (f) => f['type'] == 'call.video_upgrade_response' && f['accepted'] == true,
      ),
      isTrue,
    );

    // Mid-call add participant promotes cleanly to GroupCallController.
    ctrl.addParticipantToCall('u_carol');
    expect(
      ws.sentFrames.any(
        (f) =>
            f['type'] == 'call.add_participant' &&
            f['targetUserId'] == 'u_carol',
      ),
      isTrue,
    );

    ws.emit(
      WsCallPromotedToConferenceEvent(
        callId: callId,
        conversationId: 'conf_$callId',
        mediaType: 'video',
        participants: const <WsGroupCallParticipant>[
          WsGroupCallParticipant(
            userId: 'u_bob',
            username: 'bob',
            displayName: 'Bob',
          ),
          WsGroupCallParticipant(
            userId: 'u_carol',
            username: 'carol',
            displayName: 'Carol',
          ),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(container.read(callControllerProvider).phase, CallPhase.idle);
    expect(
      container.read(groupCallControllerProvider).phase,
      equals(GroupCallPhase.connected),
    );
    expect(
      ws.sentFrames.any((f) => f['type'] == 'call.end'),
      isFalse,
    );
  });

  testWidgets('ChatThreadScreen AppBar omits shield-tick verified_user icon',
      (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.upsertConversations([
      LocalConversationsCompanion(
        id: const Value('c_p7'),
        type: const Value('dm'),
        peerUserId: const Value('u_peer'),
        peerUsername: const Value('peer'),
        peerDisplayName: const Value('Peer'),
        peerIdentityPubKey: const Value('pub_key_123'),
        lastMessageAt: Value(now),
        updatedAt: Value(now),
      ),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
          databaseProvider.overrideWithValue(db),
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ChatThreadScreen(conversationId: 'c_p7'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byIcon(Icons.verified_user_outlined), findsNothing);
    expect(find.byIcon(Icons.call_outlined), findsOneWidget);
    expect(find.byIcon(Icons.videocam_outlined), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('ChatsListScreen renders hairline New pill button without FAB',
      (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
          databaseProvider.overrideWithValue(db),
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
          wsStatusProvider.overrideWith(
            (_) => Stream<WsConnectionStatus>.value(WsConnectionStatus.connected),
          ),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ChatsListScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('New'), findsOneWidget);
    expect(find.byIcon(Icons.add_comment_outlined), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('maybeShowPermissionsOnboarding skips cleanly when nothing missing',
      (tester) async {
    final vault = InMemoryKeyVault();
    bool shown = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                shown = await maybeShowPermissionsOnboarding(
                  context,
                  keyVault: vault,
                  missingLoader: () async => const <VoidPermissionItem>[],
                );
              },
              child: const Text('Check'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Check'));
    await tester.pumpAndSettle();

    expect(shown, isFalse);
    expect(find.text('Permissions setup'), findsNothing);
    expect(await vault.read(kPermissionsOnboardedKey), equals('true'));
  });
}
