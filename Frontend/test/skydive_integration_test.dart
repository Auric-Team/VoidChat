import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/core/skydive/skydive_controller.dart';
import 'package:voidchat/core/skydive/skydive_protocol.dart';
import 'package:voidchat/core/skydive/skydive_safety.dart';
import 'package:voidchat/features/chats/chat_repository.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';
import 'package:voidchat/features/skydive/skydive_screen.dart';
import 'package:voidchat/features/skydive/widgets/void_bot_orb.dart';

class _TestAuthNotifier extends AuthStateNotifier {
  _TestAuthNotifier(this._initial);
  final AuthSessionState _initial;

  @override
  AuthSessionState build() => _initial;
}

class _DummyWs extends WsClient {
  _DummyWs() : super(tokenProvider: () async => 'test-token');
}

class _LiveVoiceTestController extends SkydiveController {
  @override
  SkydiveState build() => const SkydiveState(
        connectionStatus: SkydiveConnectionStatus.connected,
        isLiveVoiceActive: true,
        voicePhase: SkydiveVoicePhase.listening,
      );

  @override
  Future<void> refreshNativeStatus() async {}

  @override
  Future<void> connect() async {}

  @override
  void toggleVoiceMute() {
    final nextMuted = !state.isVoiceMuted;
    state = state.copyWith(
      isVoiceMuted: nextMuted,
      voicePhase:
          nextMuted ? SkydiveVoicePhase.muted : SkydiveVoicePhase.listening,
    );
  }

  @override
  Future<void> toggleLiveVoice() async {
    state = state.copyWith(
      isLiveVoiceActive: false,
      isVoiceMuted: false,
      voicePhase: SkydiveVoicePhase.idle,
    );
  }
}

void main() {
  group('Open Skydive Protocol v1 Codec', () {
    test('encodes and decodes 13-byte big-endian >BdI binary frames with float64 seconds', () {
      final payload = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      final tsSec = 1735103323.425;
      final encoded = SkydiveProtocol.encodeMediaFrame(
        kind: SkydiveProtocol.mediaKindScreenFrame,
        tsSeconds: tsSec,
        seq: 42,
        payload: payload,
      );

      expect(encoded.length, equals(13 + payload.length));
      final decoded = SkydiveProtocol.decodeMediaFrame(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.kind, equals(1));
      expect(decoded.seq, equals(42));
      expect(decoded.tsSeconds, closeTo(tsSec, 1e-6));
      expect(decoded.payload, equals(payload));
    });

    test('encodeEnvelope strips null optional keys for additionalProperties: false', () {
      final raw = SkydiveProtocol.encodeEnvelope(
        type: 'session.create',
        data: <String, dynamic>{
          'mode': 'dry-run',
          'modes': <String>['dry-run'],
          'target_app': null,
        },
        id: null,
        session: null,
        tsSeconds: 100.5,
      );
      final map = jsonDecode(raw) as Map<String, dynamic>;
      expect(map.containsKey('id'), isFalse);
      expect(map.containsKey('session'), isFalse);
      expect((map['data'] as Map<String, dynamic>).containsKey('target_app'), isFalse);
      expect((map['data'] as Map<String, dynamic>)['mode'], equals('dry-run'));
    });

    test('wrapPcm16AsWav produces valid 44-byte RIFF/WAVE header', () {
      final pcm = Uint8List(480);
      final wav = SkydiveProtocol.wrapPcm16AsWav(pcm);
      expect(wav.length, equals(44 + 480));
      expect(ascii.decode(wav.sublist(0, 4)), equals('RIFF'));
      expect(ascii.decode(wav.sublist(8, 12)), equals('WAVE'));
    });

    test('parses Open Skydive command lines accurately', () {
      final clickEl = ParsedSkydiveCommand.parse('click #7');
      expect(clickEl.verb, equals('click'));
      expect(clickEl.elementN, equals(7));

      final typeCmd = ParsedSkydiveCommand.parse('type #3 "hello world"');
      expect(typeCmd.verb, equals('type'));
      expect(typeCmd.elementN, equals(3));
      expect(typeCmd.text, equals('hello world'));

      final openCmd = ParsedSkydiveCommand.parse('open "Settings"');
      expect(openCmd.verb, equals('open'));
      expect(openCmd.app, equals('Settings'));

      final scrollDown = ParsedSkydiveCommand.parse('scroll down');
      expect(scrollDown.verb, equals('scroll'));
      expect(scrollDown.dy, greaterThan(0));

      final boxDraw = ParsedSkydiveCommand.parse('box #2 "Tap here" color=green keep');
      expect(boxDraw.isDrawVerb, isTrue);
      expect(boxDraw.elementN, equals(2));
      expect(boxDraw.text, equals('Tap here'));
      expect(boxDraw.color, equals('green'));
      expect(boxDraw.keep, isTrue);

      final clickLabel = ParsedSkydiveCommand.parse('click "Send"');
      expect(clickLabel.verb, equals('click'));
      expect(clickLabel.elementN, isNull);
      expect(clickLabel.x, isNull);
      expect(clickLabel.text, equals('Send'));

      final longClickLabel = ParsedSkydiveCommand.parse('long_click "Settings"');
      expect(longClickLabel.verb, equals('long_press'));
      expect(longClickLabel.elementN, isNull);
      expect(longClickLabel.text, equals('Settings'));
    });

    test('SkydiveSettings defaults confirmations off and migrates schema v2 -> v3', () {
      const defaults = SkydiveSettings();
      expect(defaults.confirmations, isFalse);
      final migrated = SkydiveSettings.fromJson(const <String, dynamic>{
        'schemaVersion': 2,
        'engine': 'brain',
        'mode': 'drive',
        'confirmations': true,
      });
      expect(migrated.confirmations, isFalse);
      final optedIn = SkydiveSettings.fromJson(const <String, dynamic>{
        'schemaVersion': 3,
        'engine': 'brain',
        'mode': 'drive',
        'confirmations': true,
      });
      expect(optedIn.confirmations, isTrue);
    });
  });

  group('Deterministic Client-Side Safety Gate', () {
    test('blocks protected auth/recovery screens, Guide mutating inputs, and dangerous targets', () {
      final gate = SkydiveClientSafetyGate();

      final authBlock = gate.evaluate(
        command: ParsedSkydiveCommand.parse('click #1'),
        mode: SkydiveMode.drive,
        confirmationsEnabled: true,
        confirmEveryAction: false,
        currentVoidChatRoute: '/auth/recovery',
      );
      expect(authBlock.kind, equals(SkydiveSafetyVerdictKind.block));

      final guideBlock = gate.evaluate(
        command: ParsedSkydiveCommand.parse('click #2'),
        mode: SkydiveMode.guide,
        confirmationsEnabled: false,
        confirmEveryAction: false,
      );
      expect(guideBlock.kind, equals(SkydiveSafetyVerdictKind.block));

      final installBlock = gate.evaluate(
        command: ParsedSkydiveCommand.parse('click #4'),
        mode: SkydiveMode.drive,
        confirmationsEnabled: false,
        confirmEveryAction: false,
        frontmostPackage: 'com.android.packageinstaller',
      );
      expect(installBlock.kind, equals(SkydiveSafetyVerdictKind.block));
    });

    test('requires confirmation for Send/Delete/Pay and breaks 3-repeat stuck loops', () {
      final gate = SkydiveClientSafetyGate();

      final sendVerdict = gate.evaluate(
        command: ParsedSkydiveCommand.parse('click #5'),
        mode: SkydiveMode.drive,
        confirmationsEnabled: true,
        confirmEveryAction: false,
        targetElementLabel: 'Send message',
      );
      expect(sendVerdict.kind, equals(SkydiveSafetyVerdictKind.confirm));

      gate.resetTask();
      final cmd = ParsedSkydiveCommand.parse('click #9');
      expect(
        gate.evaluate(
          command: cmd,
          mode: SkydiveMode.drive,
          confirmationsEnabled: true,
          confirmEveryAction: false,
          targetElementLabel: 'Search',
        ).kind,
        equals(SkydiveSafetyVerdictKind.allow),
      );
      expect(
        gate.evaluate(
          command: cmd,
          mode: SkydiveMode.drive,
          confirmationsEnabled: true,
          confirmEveryAction: false,
          targetElementLabel: 'Search',
        ).kind,
        equals(SkydiveSafetyVerdictKind.allow),
      );
      expect(
        gate.evaluate(
          command: cmd,
          mode: SkydiveMode.drive,
          confirmationsEnabled: true,
          confirmEveryAction: false,
          targetElementLabel: 'Search',
        ).kind,
        equals(SkydiveSafetyVerdictKind.block),
      );
    });
  });

  group('Bot Orb & Void Agent Chat UI Tests', () {
    testWidgets('ChatsListScreen displays the homescreen VoidBotOrb', (tester) async {
      final vault = InMemoryKeyVault();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            keyVaultProvider.overrideWithValue(vault),
            wsClientProvider.overrideWithValue(_DummyWs()),
            conversationsStreamProvider.overrideWith(
              (ref) => Stream<List<LocalConversation>>.value(
                const <LocalConversation>[],
              ),
            ),
            authStateProvider.overrideWith(
              () => _TestAuthNotifier(
                const AuthSessionState.authenticated(
                  AuthUserSession(
                    userId: 'u_1',
                    deviceId: 'd_1',
                    username: 'auric',
                    displayName: 'Auric',
                    identityPubKey: 'pub_1',
                  ),
                ),
              ),
            ),
          ],
          child: MaterialApp(
            theme: VoidTheme.dark,
            home: const ChatsListScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.byKey(const ValueKey<String>('void_homescreen_bot_orb')),
        findsOneWidget,
      );
      expect(find.byType(VoidBotOrb), findsOneWidget);
    });

    testWidgets(
      'SkydiveScreen uses clean normal-chat layout with collapsible steps and inline safety confirmation',
      (tester) async {
        final vault = InMemoryKeyVault();
        await vault.write(
          'voidchat.skydive.settings.v1',
          jsonEncode(<String, dynamic>{
            'schemaVersion': SkydiveSettings.currentSchemaVersion,
            'engine': SkydiveEngineKind.demoDryRun.id,
            'mode': 'dry-run',
            'confirmations': true,
          }),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              keyVaultProvider.overrideWithValue(vault),
            ],
            child: MaterialApp(
              theme: VoidTheme.dark,
              home: const SkydiveScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Clean AppBar: Void Agent title + single Settings icon (no cluttered icons).
        expect(find.text('Void Agent'), findsOneWidget);
        expect(find.byTooltip('Settings'), findsOneWidget);
        expect(find.byTooltip('History'), findsNothing);
        expect(find.byTooltip('Trace'), findsNothing);
        expect(find.byTooltip('Pin overlay bar'), findsNothing);
        expect(find.byTooltip('Capture screen'), findsNothing);

        // No mode segmented bar or pinned ANSWER box on main screen.
        expect(find.text('Dry-Run'), findsNothing);
        expect(find.text('Guide'), findsNothing);
        expect(find.text('Drive'), findsNothing);
        expect(find.text('ANSWER'), findsNothing);

        // Minimal empty state + composer.
        expect(find.text('What should I do on your phone?'), findsOneWidget);
        expect(find.text('Ask Void Agent...'), findsOneWidget);
        expect(find.byTooltip('Live voice'), findsOneWidget);
        expect(find.text('Open Chrome'), findsOneWidget);
        expect(find.text('Open Settings'), findsOneWidget);
        expect(find.text('Send a test message'), findsOneWidget);

        // Tap risky demo prompt -> inline safety confirmation card inside chat stream.
        await tester.tap(find.text('Send a test message'));
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.text('Confirm action'), findsOneWidget);
        expect(find.text('Approve'), findsOneWidget);
        expect(find.text('Deny'), findsOneWidget);

        // Approve -> confirmation clears, clean reply bubble appears with collapsible steps pill (no pinned ANSWER box).
        await tester.tap(find.text('Approve'));
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.text('Confirm action'), findsNothing);
        expect(find.text('ANSWER'), findsNothing);
        expect(find.textContaining('step'), findsOneWidget);

        // Expand the collapsible steps pill cleanly.
        await tester.tap(find.textContaining('step'));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.textContaining('click'), findsWidgets);

        // Open clean 3-section Settings sheet and verify AI Brain / Control Mode / Session.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        expect(find.text('AI BRAIN'), findsOneWidget);
        expect(find.text('Auto Server Brain'), findsOneWidget);
        expect(find.text('Direct API Key'), findsOneWidget);
        expect(find.text('CONTROL MODE'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Clear conversation'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('SESSION'), findsOneWidget);
        expect(find.text('Clear conversation'), findsOneWidget);
      },
    );

    testWidgets(
      'SkydiveScreen renders monochrome Live Voice Dock with mute and end controls',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              skydiveControllerProvider.overrideWith(
                _LiveVoiceTestController.new,
              ),
            ],
            child: MaterialApp(
              theme: VoidTheme.dark,
              home: const SkydiveScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('Listening...'), findsWidgets);
        expect(find.text('Ask Void Agent...'), findsNothing);
        expect(find.byTooltip('Mute mic'), findsOneWidget);
        expect(find.byTooltip('End voice'), findsOneWidget);

        await tester.tap(find.byTooltip('Mute mic'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('Muted'), findsWidgets);
        expect(find.byTooltip('Unmute mic'), findsOneWidget);

        await tester.tap(find.byTooltip('End voice'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('Ask Void Agent...'), findsOneWidget);
        expect(find.byTooltip('Live voice'), findsOneWidget);
      },
    );
  });
}
