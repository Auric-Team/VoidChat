import 'dart:async';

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
import 'package:voidchat/features/calls/call_screen.dart';
import 'package:voidchat/features/camera/camera_tab_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/chats/group_info_screen.dart';
import 'package:voidchat/features/chats/widgets/attachment_sheets.dart';
import 'package:voidchat/features/chats/widgets/rich_message_bubbles.dart';
import 'package:voidchat/features/chats/widgets/void_active_badge.dart';

class _FakeGroupWsClient extends WsClient {
  _FakeGroupWsClient() : super(tokenProvider: () async => 'test-token');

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
    sentFrames.add(<String, dynamic>{'type': 'call.invite', 'callId': callId});
    return true;
  }

  @override
  bool sendGroupCallStart({
    required String conversationId,
    required String mediaType,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.start',
      'conversationId': conversationId,
      'mediaType': mediaType,
    });
    return true;
  }

  @override
  bool sendGroupCallJoin({required String callId}) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.join',
      'callId': callId,
    });
    return true;
  }

  @override
  bool sendGroupCallLeave({required String callId}) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.leave',
      'callId': callId,
    });
    return true;
  }

  @override
  bool sendGroupCallOffer({
    required String callId,
    required String targetUserId,
    required String sdp,
    String sdpType = 'offer',
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.offer',
      'callId': callId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
    return true;
  }

  @override
  bool sendGroupCallAnswer({
    required String callId,
    required String targetUserId,
    required String sdp,
    String sdpType = 'answer',
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.answer',
      'callId': callId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'sdpType': sdpType,
    });
    return true;
  }

  @override
  bool sendGroupCallIce({
    required String callId,
    required String targetUserId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    sentFrames.add(<String, dynamic>{
      'type': 'group_call.ice',
      'callId': callId,
      'targetUserId': targetUserId,
      'candidate': candidate,
      'sdpMid': sdpMid,
      'sdpMLineIndex': sdpMLineIndex,
    });
    return true;
  }

  @override
  Future<void> dispose() async {
    await _events.close();
  }
}

class _FakeDriver implements WebRtcCallDriver {
  bool disposed = false;
  bool muted = false;
  bool speakerOn = false;
  bool cameraOff = false;
  bool frontCamera = true;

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
  }) async {}

  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(sdp: 'v=0-grp-offer', type: 'offer');

  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(sdp: 'v=0-grp-answer', type: 'answer');

  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {}

  @override
  Future<void> addIceCandidate(CallIceCandidateData candidate) async {}

  @override
  Future<void> setMuted(bool muted) async => this.muted = muted;

  @override
  Future<void> setSpeakerOn(bool speakerOn) async => this.speakerOn = speakerOn;

  @override
  Future<void> setCameraOff(bool cameraOff) async => this.cameraOff = cameraOff;

  @override
  Future<void> upgradeToVideo() async {}

  @override
  Future<bool> switchCamera() async {
    frontCamera = !frontCamera;
    return frontCamera;
  }

  @override
  Future<String?> detectConnectionRoute() async => 'MESH · P2P';

  @override
  Future<void> dispose() async => disposed = true;
}

LocalMessage _fakeMessage({
  required String id,
  required String kind,
  required String plaintext,
}) {
  return LocalMessage(
    id: id,
    conversationId: 'c_1',
    senderId: 'u_alice',
    kind: kind,
    ciphertext: '',
    nonce: '',
    plaintext: plaintext,
    status: 'sent',
    createdAt: 1700000000000,
    reactionsJson: '{}',
  );
}

void main() {
  testWidgets('VoidAvatarWithPresence shows VoidActiveBadge only when active',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: const Scaffold(
          body: Row(
            children: [
              VoidAvatarWithPresence(
                displayName: 'Alice',
                isActive: true,
                showPresence: true,
              ),
              VoidAvatarWithPresence(
                displayName: 'Bob',
                isActive: false,
                showPresence: true,
              ),
              VoidAvatarWithPresence(
                displayName: 'Crew',
                isActive: true,
                showPresence: true,
                isGroup: true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.byType(VoidActiveBadge), findsOneWidget);
  });

  test('RichPayloadMeta roundtrip & formatMessagePreview for Phase 5 kinds', () {
    const meta = RichPayloadMeta(
      fileName: 'spec.pdf',
      sizeBytes: 2048,
      durationMs: 12000,
      lat: 28.6139,
      lng: 77.2090,
      label: 'New Delhi',
      gifUrl: 'https://media.example.com/a.gif',
      gifPreviewUrl: 'https://media.example.com/a_prev.gif',
      gifTitle: 'Wave',
      width: 320,
      height: 240,
    );

    final parsed = RichPayloadMeta.tryParse(meta.toJsonString());
    expect(parsed, isNotNull);
    expect(parsed!.fileName, equals('spec.pdf'));
    expect(parsed.sizeBytes, equals(2048));
    expect(parsed.lat, closeTo(28.6139, 0.0001));
    expect(parsed.lng, closeTo(77.2090, 0.0001));
    expect(parsed.gifUrl, equals('https://media.example.com/a.gif'));
    expect(formatBytes(2048), equals('2.0 KB'));

    expect(formatMessagePreview(kind: 'file', plaintext: null), equals('File'));
    expect(
      formatMessagePreview(kind: 'video', plaintext: null),
      equals('Video'),
    );
    expect(
      formatMessagePreview(kind: 'location', plaintext: null),
      equals('Location'),
    );
    expect(formatMessagePreview(kind: 'gif', plaintext: null), equals('GIF'));
  });

  testWidgets('FileMessageBubble & LocationMessageBubble render cleanly',
      (tester) async {
    final fileMsg = _fakeMessage(
      id: 'm_file',
      kind: 'file',
      plaintext: const RichPayloadMeta(
        fileName: 'report.pdf',
        sizeBytes: 512000,
      ).toJsonString(),
    );
    final locMsg = _fakeMessage(
      id: 'm_loc',
      kind: 'location',
      plaintext: const RichPayloadMeta(
        lat: 37.7749,
        lng: -122.4194,
        label: 'HQ',
      ).toJsonString(),
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: Scaffold(
            body: Column(
              children: [
                FileMessageBubble(message: fileMsg, isOutgoing: true),
                LocationMessageBubble(message: locMsg, isOutgoing: false),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text('PDF'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('500.0 KB'), findsOneWidget);
    expect(find.text('Open in Maps'), findsOneWidget);
    expect(find.text('37.77490, -122.41940'), findsOneWidget);
  });

  testWidgets('showVoidGifSheet loads, searches, and returns selected GIF',
      (tester) async {
    SelectedGif? selected;
    final queries = <String>[];

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  selected = await showVoidGifSheet(
                    context,
                    loaderOverride: (query) async {
                      queries.add(query);
                      return const <SelectedGif>[
                        SelectedGif(
                          id: 'g_1',
                          title: 'Nod',
                          previewUrl: '',
                          url: '',
                          width: 200,
                          height: 150,
                        ),
                      ];
                    },
                  );
                },
                child: const Text('Open GIFs'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open GIFs'));
    await tester.pumpAndSettle();
    expect(queries, equals(<String>['']));

    await tester.tap(
      find.descendant(
        of: find.byType(GridView),
        matching: find.byType(GestureDetector),
      ).first,
    );
    await tester.pumpAndSettle();
    expect(selected?.id, equals('g_1'));
  });

  test('ServerFilterItem.fromJson & GroupDetailsData.fromJson parse Phase 5 payloads',
      () {
    final filter = ServerFilterItem.fromJson(<String, dynamic>{
      'id': 'noir_mono',
      'name': 'Noir Mono',
      'category': 'mono',
      'description': 'High contrast B&W',
      'isDefault': true,
      'installed': true,
      'matrix': List<double>.filled(20, 0.5),
    });
    expect(filter.id, equals('noir_mono'));
    expect(filter.matrix.length, equals(20));
    expect(filter.isDefault, isTrue);

    final fallback = ServerFilterItem.fromJson(<String, dynamic>{
      'id': 'bad',
      'matrix': <double>[1, 2],
    });
    expect(fallback.matrix.length, equals(20));

    final group = GroupDetailsData.fromJson(<String, dynamic>{
      'conversation': <String, dynamic>{
        'id': 'g_1',
        'title': 'Ops',
      },
      'myRole': 'owner',
      'members': <Map<String, dynamic>>[],
      'activeCall': <String, dynamic>{
        'callId': 'gc_1',
        'mediaType': 'video',
        'participantCount': 3,
      },
    });
    expect(group.activeCall?.callId, equals('gc_1'));
    expect(group.activeCall?.mediaType, equals(CallMediaType.video));
    expect(group.activeCall?.participantCount, equals(3));

    final groupNoCall = GroupDetailsData.fromJson(<String, dynamic>{
      'conversation': <String, dynamic>{'id': 'g_2', 'title': 'Quiet'},
      'myRole': 'member',
      'members': <Map<String, dynamic>>[],
      'activeCall': null,
    });
    expect(groupNoCall.activeCall, isNull);
  });

  test('GroupCallController start, participants, ring, decline, and leave',
      () async {
    final ws = _FakeGroupWsClient();
    final driver = _FakeDriver();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
        databaseProvider.overrideWithValue(db),
        authHeadersProvider.overrideWith((_) async => const <String, String>{}),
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
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    final ctrl = container.read(groupCallControllerProvider.notifier);
    await ctrl.startGroupCall(
      conversationId: 'g_1',
      groupTitle: 'Ops',
      mediaType: CallMediaType.video,
    );
    expect(
      ws.sentFrames.first['type'],
      equals('group_call.start'),
    );
    expect(
      container.read(groupCallControllerProvider).phase,
      equals(GroupCallPhase.connecting),
    );

    ws.emit(
      const WsGroupCallParticipantsEvent(
        callId: 'gc_100',
        conversationId: 'g_1',
        mediaType: 'video',
        participants: <WsGroupCallParticipant>[
          WsGroupCallParticipant(
            userId: 'u_other',
            username: 'other',
            displayName: 'Other',
          ),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final joined = container.read(groupCallControllerProvider);
    expect(joined.phase, equals(GroupCallPhase.connected));
    expect(
      joined.activeCallsByConversation['g_1']?.participantCount,
      equals(1),
    );

    await ctrl.leaveGroupCall();
    expect(ws.sentFrames.last['type'], equals('group_call.leave'));
    expect(
      container.read(groupCallControllerProvider).phase,
      equals(GroupCallPhase.ended),
    );
    expect(driver.disposed, isTrue);

    ws.emit(
      const WsGroupCallRingEvent(
        callId: 'gc_200',
        conversationId: 'g_2',
        groupTitle: 'Studio',
        mediaType: 'audio',
        startedBy: WsCallCaller(
          id: 'u_bob',
          username: 'bob',
          displayName: 'Bob',
        ),
        participants: <WsGroupCallParticipant>[
          WsGroupCallParticipant(
            userId: 'u_bob',
            username: 'bob',
            displayName: 'Bob',
          ),
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(groupCallControllerProvider).phase,
      equals(GroupCallPhase.ringing),
    );

    ctrl.declineGroupRing();
    expect(
      container.read(groupCallControllerProvider).phase,
      equals(GroupCallPhase.idle),
    );
  });

  testWidgets('CallScreen renders cleanly during outgoing video call state',
      (tester) async {
    final ws = _FakeGroupWsClient();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
        databaseProvider.overrideWithValue(db),
        authHeadersProvider.overrideWith((_) async => const <String, String>{}),
        wsClientProvider.overrideWithValue(ws),
        callNativeBridgeProvider.overrideWithValue(
          VoidCallNativeBridge(enabledOverride: false),
        ),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const Scaffold(body: CallScreen()),
        ),
      ),
    );
    unawaited(
      container.read(callControllerProvider.notifier).startCall(
            peer: const CallPeer(
              id: 'u_zoe',
              username: 'zoe',
              displayName: 'Zoe Park',
            ),
            mediaType: CallMediaType.video,
          ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CallScreen), findsOneWidget);
    expect(find.text('Zoe Park'), findsOneWidget);

    // Hide video chrome by tapping screen; controls must be wrapped in IgnorePointer(ignoring: true).
    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    final ignorePointers = tester.widgetList<IgnorePointer>(
      find.descendant(
        of: find.byType(AnimatedOpacity),
        matching: find.byType(IgnorePointer),
      ),
    );
    expect(ignorePointers.any((w) => w.ignoring), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await tester.runAsync(db.close);
  });
}
