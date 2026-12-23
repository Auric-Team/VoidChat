import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/calls/call_bridge.dart';
import 'package:voidchat/core/calls/webrtc_call_service.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/features/calls/call_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/profile/profile_screen.dart';
import 'package:voidchat/features/profile/user_profile_screen.dart';

class _TestAuthNotifier extends AuthStateNotifier {
  _TestAuthNotifier(this._initial);
  final AuthSessionState _initial;

  @override
  AuthSessionState build() => _initial;
}

class _TestCallController extends CallController {
  _TestCallController(this._initial);
  final CallState _initial;

  @override
  CallState build() => _initial;
}

class _DummyWs extends WsClient {
  _DummyWs() : super(tokenProvider: () async => 't');
}

void main() {
  test('formatLastActive covers all 7 presence states cleanly', () {
    final now = DateTime(2026, 12, 23, 18, 30, 0);

    expect(
      formatLastActive(null, isActive: true, now: now),
      equals('Active now'),
    );
    expect(
      formatLastActive(null, isActive: false, now: now),
      equals('End-to-end encrypted'),
    );
    expect(
      formatLastActive(
        now.subtract(const Duration(seconds: 25)).millisecondsSinceEpoch,
        isActive: false,
        now: now,
      ),
      equals('Active moments ago'),
    );
    expect(
      formatLastActive(
        now.subtract(const Duration(minutes: 14)).millisecondsSinceEpoch,
        isActive: false,
        now: now,
      ),
      equals('Active 14m ago'),
    );
    expect(
      formatLastActive(
        DateTime(2026, 12, 23, 9, 5).millisecondsSinceEpoch,
        isActive: false,
        now: now,
      ),
      equals('Active today · 09:05'),
    );
    expect(
      formatLastActive(
        DateTime(2026, 12, 22, 21, 40).millisecondsSinceEpoch,
        isActive: false,
        now: now,
      ),
      equals('Active yesterday · 21:40'),
    );
    expect(
      formatLastActive(
        DateTime(2026, 12, 10, 11, 0).millisecondsSinceEpoch,
        isActive: false,
        now: now,
      ),
      equals('Active Dec 10'),
    );
  });

  test('SDP tuning & classifyCallQualityTier adapt cleanly for weak networks',
      () {
    const rawSdp = 'v=0\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
        'a=rtpmap:111 opus/48000/2\r\n'
        'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
        'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
        'a=rtpmap:96 H264/90000\r\n'
        'a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1\r\n';

    final tuned = DefaultWebRtcCallDriver.tuneSdpForHd(rawSdp);
    expect(tuned, contains('ptime=20'));
    expect(tuned, contains('useinbandfec=1'));
    expect(tuned, contains('maxaveragebitrate=64000'));
    expect(tuned, contains('maxplaybackrate=48000'));
    expect(RegExp('minptime=10').allMatches(tuned).length, equals(1));
    expect(RegExp('useinbandfec=1').allMatches(tuned).length, equals(1));
    expect(tuned, contains('b=AS:4500'));
    expect(tuned, contains('x-google-start-bitrate=2000'));
    expect(tuned, contains('x-google-min-bitrate=1200'));
    expect(tuned, contains('x-google-max-bitrate=4500'));

    expect(
      classifyCallQualityTier(rttMs: 42, packetLossPct: 0.4),
      equals(CallQualityTier.hd1080),
    );
    expect(
      classifyCallQualityTier(rttMs: 180, packetLossPct: 1.0),
      equals(CallQualityTier.hd720),
    );
    expect(
      classifyCallQualityTier(rttMs: 80, packetLossPct: 3.5),
      equals(CallQualityTier.hd720),
    );
    expect(
      classifyCallQualityTier(rttMs: 320, packetLossPct: 1.0),
      equals(CallQualityTier.voicePriority),
    );
    expect(
      classifyCallQualityTier(rttMs: 90, packetLossPct: 8.5),
      equals(CallQualityTier.voicePriority),
    );
  });

  test('UserProfileData.fromJson parses online & lastSeenAt with privacy null',
      () {
    final visible = UserProfileData.fromJson(<String, dynamic>{
      'online': true,
      'lastSeenAt': 1700000000000,
      'user': <String, dynamic>{
        'id': 'u_1',
        'username': 'sam',
        'displayName': 'Sam',
        'identityPubKey': 'pub',
      },
    });
    expect(visible.online, isTrue);
    expect(visible.lastSeenAt, equals(1700000000000));

    final hidden = UserProfileData.fromJson(<String, dynamic>{
      'online': false,
      'lastSeenAt': null,
      'user': <String, dynamic>{
        'id': 'u_2',
        'username': 'mia',
        'displayName': 'Mia',
        'identityPubKey': 'pub',
      },
    });
    expect(hidden.online, isFalse);
    expect(hidden.lastSeenAt, isNull);
  });

  testWidgets('CallScreen renders adaptive quality badge for all 3 tiers',
      (tester) async {
    Future<void> pumpTier(CallQualityTier tier, String expected) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
          databaseProvider.overrideWithValue(db),
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
          wsClientProvider.overrideWithValue(_DummyWs()),
          callNativeBridgeProvider.overrideWithValue(
            VoidCallNativeBridge(enabledOverride: false),
          ),
          callControllerProvider.overrideWith(
            () => _TestCallController(
              CallState(
                phase: CallPhase.connected,
                callId: 'c_q',
                peer: const CallPeer(
                  id: 'u_p',
                  username: 'peer',
                  displayName: 'Peer',
                ),
                mediaType: CallMediaType.audio,
                qualityTier: tier,
                connectionRoute: 'ULTRA HD · P2P',
              ),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: VoidTheme.dark,
            home: const CallScreen(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(expected), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.runAsync(db.close);
    }

    await pumpTier(CallQualityTier.hd1080, 'ULTRA HD · P2P');
    await pumpTier(CallQualityTier.hd720, 'HD · ADAPTIVE');
    await pumpTier(
      CallQualityTier.voicePriority,
      'WEAK SIGNAL · VOICE PRIORITY',
    );
  });

  testWidgets('ProfileScreen renders Share activity status privacy switch',
      (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(InMemoryKeyVault()),
          databaseProvider.overrideWithValue(db),
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
          authStateProvider.overrideWith(
            () => _TestAuthNotifier(
              const AuthSessionState.authenticated(
                AuthUserSession(
                  userId: 'u_self',
                  deviceId: 'dev_1',
                  username: 'abhi',
                  displayName: 'Abhi',
                  identityPubKey: 'pk_1',
                ),
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ProfileScreen(),
        ),
      ),
    );
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Share activity status'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Share activity status'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });
}
