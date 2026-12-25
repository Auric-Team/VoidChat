import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/media/media_compressor.dart';
import 'package:voidchat/core/network/api_client.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/core/skydive/skydive_controller.dart';
import 'package:voidchat/features/chats/chat_repository.dart';
import 'package:voidchat/features/chats/chat_thread_screen.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';
import 'package:voidchat/features/skydive/skydive_screen.dart';

class _TestAuthNotifier extends AuthStateNotifier {
  _TestAuthNotifier(this._initial);
  final AuthSessionState _initial;

  @override
  AuthSessionState build() => _initial;
}

class _NoopWsClient extends WsClient {
  _NoopWsClient() : super(tokenProvider: () async => 'test-token');

  @override
  bool get isConnected => true;

  @override
  bool sendTypingStart(String conversationId) => true;

  @override
  bool sendTypingStop(String conversationId) => true;
}

class _FakeChatRepository extends ChatRepository {
  _FakeChatRepository({
    required super.db,
    required super.ws,
    required super.e2ee,
    required super.api,
  }) : super(
          compressor: MediaCompressor(),
          getSelfUserId: () => 'u_self',
          getActiveConversationId: () => 'c_focus',
        );

  final List<({String text, String? replyToId})> sentMessages =
      <({String text, String? replyToId})>[];
  final List<({String messageId, String newText})> editedMessages =
      <({String messageId, String newText})>[];

  @override
  Future<String?> syncMessages(
    String conversationId, {
    String? before,
    int limit = 50,
  }) async =>
      null;

  @override
  Future<void> markConversationRead(
    String conversationId, {
    String? latestMessageId,
  }) async {}

  @override
  Future<void> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToId,
  }) async {
    sentMessages.add((text: text, replyToId: replyToId));
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.upsertMessage(
      LocalMessagesCompanion(
        id: Value('m_sent_${sentMessages.length}'),
        conversationId: Value(conversationId),
        senderId: const Value('u_self'),
        kind: const Value('text'),
        ciphertext: const Value(''),
        nonce: const Value(''),
        plaintext: Value(text),
        replyToId: Value(replyToId),
        status: const Value('sent'),
        createdAt: Value(now),
      ),
    );
  }

  @override
  Future<void> editMessage({
    required String messageId,
    required String conversationId,
    required String newText,
  }) async {
    editedMessages.add((messageId: messageId, newText: newText));
    final existing = await db.getMessageById(messageId);
    if (existing != null) {
      await db.upsertMessage(
        LocalMessagesCompanion(
          id: Value(existing.id),
          conversationId: Value(existing.conversationId),
          senderId: Value(existing.senderId),
          kind: Value(existing.kind),
          ciphertext: Value(existing.ciphertext),
          nonce: Value(existing.nonce),
          plaintext: Value(newText),
          status: Value(existing.status),
          createdAt: Value(existing.createdAt),
          editedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );
    }
  }
}

class _RecordingSkydiveController extends SkydiveController {
  final List<String> sentPrompts = <String>[];

  @override
  SkydiveState build() => const SkydiveState(
        connectionStatus: SkydiveConnectionStatus.connected,
      );

  @override
  Future<void> refreshNativeStatus() async {}

  @override
  Future<void> connect() async {}

  @override
  Future<void> sendPrompt(String prompt, {bool replay = false}) async {
    sentPrompts.add(prompt);
  }
}

Future<({AppDatabase db, _FakeChatRepository repo})> _pumpChatThread(
  WidgetTester tester, {
  List<LocalMessagesCompanion> seedMessages = const <LocalMessagesCompanion>[],
}) async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final vault = InMemoryKeyVault();
  final ws = _NoopWsClient();
  final e2ee = E2eeService(vault: vault);
  final api = ApiClient(tokenStore: TokenStore(vault));
  final repo = _FakeChatRepository(db: db, ws: ws, e2ee: e2ee, api: api);
  final now = DateTime.now().millisecondsSinceEpoch;

  await db.upsertConversations([
    LocalConversationsCompanion(
      id: const Value('c_focus'),
      type: const Value('dm'),
      peerUserId: const Value('u_peer'),
      peerUsername: const Value('pratik'),
      peerDisplayName: const Value('Pratik'),
      peerIdentityPubKey: const Value('pub_peer'),
      lastMessageAt: Value(now),
      updatedAt: Value(now),
    ),
  ]);
  for (final msg in seedMessages) {
    await db.upsertMessage(msg);
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyVaultProvider.overrideWithValue(vault),
        databaseProvider.overrideWithValue(db),
        wsClientProvider.overrideWithValue(ws),
        apiClientProvider.overrideWithValue(api),
        e2eeServiceProvider.overrideWithValue(e2ee),
        chatRepositoryProvider.overrideWithValue(repo),
        authHeadersProvider.overrideWith((_) async => const <String, String>{}),
        authStateProvider.overrideWith(
          () => _TestAuthNotifier(
            const AuthSessionState.authenticated(
              AuthUserSession(
                userId: 'u_self',
                deviceId: 'd_self',
                username: 'self',
                displayName: 'Self',
                identityPubKey: 'pub_self',
              ),
            ),
          ),
        ),
      ],
      child: MaterialApp(
        theme: VoidTheme.dark,
        home: const ChatThreadScreen(conversationId: 'c_focus'),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));

  return (db: db, repo: repo);
}

void main() {
  testWidgets(
    'ChatThreadScreen keeps composer focus across consecutive sends and unfocuses on outside tap',
    (tester) async {
      final setup = await _pumpChatThread(tester);

      final fieldFinder = find.byKey(
        const ValueKey<String>('chat_composer_text_field'),
      );
      expect(fieldFinder, findsOneWidget);

      await tester.tap(fieldFinder);
      await tester.pump();

      final editableBefore = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(editableBefore.widget.focusNode.hasFocus, isTrue);

      await tester.enterText(fieldFinder, 'Test');
      await tester.pump();
      expect(find.byTooltip('Send'), findsOneWidget);

      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(setup.repo.sentMessages.length, equals(1));
      expect(setup.repo.sentMessages.first.text, equals('Test'));
      final editableAfterFirst = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(identical(editableBefore, editableAfterFirst), isTrue);
      expect(editableAfterFirst.widget.focusNode.hasFocus, isTrue);
      expect(editableAfterFirst.widget.controller.text, isEmpty);
      expect(
        editableAfterFirst.widget.controller.selection,
        equals(const TextSelection.collapsed(offset: 0)),
      );

      // Consecutive second message without re-tapping the TextField.
      await tester.enterText(fieldFinder, 'Test2');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(setup.repo.sentMessages.length, equals(2));
      expect(setup.repo.sentMessages.last.text, equals('Test2'));
      expect(editableAfterFirst.widget.focusNode.hasFocus, isTrue);

      // Deliberate tap outside composer (on message list) dismisses focus.
      await tester.tap(find.text('Test'));
      await tester.pump();
      expect(editableAfterFirst.widget.focusNode.hasFocus, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(setup.db.close);
    },
  );

  testWidgets(
    'ChatThreadScreen keeps EditableText mounted and focused across reply and edit submits',
    (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final setup = await _pumpChatThread(
        tester,
        seedMessages: [
          LocalMessagesCompanion(
            id: const Value('m_orig'),
            conversationId: const Value('c_focus'),
            senderId: const Value('u_self'),
            kind: const Value('text'),
            ciphertext: const Value(''),
            nonce: const Value(''),
            plaintext: const Value('Original message'),
            status: const Value('sent'),
            createdAt: Value(now - 5000),
          ),
        ],
      );

      final fieldFinder = find.byKey(
        const ValueKey<String>('chat_composer_text_field'),
      );
      final initialEditable = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );

      // Trigger Reply via long-press action sheet.
      await tester.longPress(find.text('Original message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('chat_composer_capsule')), findsOneWidget);
      expect(initialEditable.widget.focusNode.hasFocus, isTrue);

      await tester.enterText(fieldFinder, 'Reply text');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey<String>('chat_composer_capsule')), findsNothing);
      final afterReplyEditable = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(identical(initialEditable, afterReplyEditable), isTrue);
      expect(afterReplyEditable.widget.focusNode.hasFocus, isTrue);
      expect(setup.repo.sentMessages.last.replyToId, equals('m_orig'));

      // Trigger Edit via long-press action sheet and save edit.
      await tester.longPress(find.text('Original message').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Save edit'), findsOneWidget);
      expect(afterReplyEditable.widget.focusNode.hasFocus, isTrue);

      await tester.enterText(fieldFinder, 'Edited message');
      await tester.pump();
      await tester.tap(find.byTooltip('Save edit'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final afterEditEditable = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(identical(initialEditable, afterEditEditable), isTrue);
      expect(afterEditEditable.widget.focusNode.hasFocus, isTrue);
      expect(setup.repo.editedMessages.length, equals(1));
      expect(setup.repo.editedMessages.first.newText, equals('Edited message'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(setup.db.close);
    },
  );

  testWidgets(
    'SkydiveScreen keeps composer focus when tapping Send and unfocuses on outside tap',
    (tester) async {
      final controller = _RecordingSkydiveController();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            skydiveControllerProvider.overrideWith(() => controller),
          ],
          child: MaterialApp(
            theme: VoidTheme.dark,
            home: const SkydiveScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final fieldFinder = find.byKey(
        const ValueKey<String>('skydive_composer_text_field'),
      );
      expect(fieldFinder, findsOneWidget);

      await tester.tap(fieldFinder);
      await tester.pump();

      final editable = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);

      await tester.enterText(fieldFinder, 'Ping agent');
      await tester.pump();
      expect(find.byTooltip('Send'), findsOneWidget);

      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.sentPrompts, equals(<String>['Ping agent']));
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(editable.widget.controller.text, isEmpty);

      // Tapping outside composer unfocuses cleanly.
      await tester.tap(find.text('Void Agent'));
      await tester.pump();
      expect(editable.widget.focusNode.hasFocus, isFalse);
    },
  );

  testWidgets(
    'Offstage ChatsListScreen TapRegion does not hide keyboard when sending in pushed ChatThreadScreen',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final vault = InMemoryKeyVault();
      final ws = _NoopWsClient();
      final e2ee = E2eeService(vault: vault);
      final api = ApiClient(tokenStore: TokenStore(vault));
      final repo = _FakeChatRepository(db: db, ws: ws, e2ee: e2ee, api: api);
      final skydiveCtrl = _RecordingSkydiveController();
      final now = DateTime.now().millisecondsSinceEpoch;

      await db.upsertConversations([
        LocalConversationsCompanion(
          id: const Value('c_focus'),
          type: const Value('dm'),
          peerUserId: const Value('u_peer'),
          peerUsername: const Value('pratik'),
          peerDisplayName: const Value('Pratik'),
          peerIdentityPubKey: const Value('pub_peer'),
          lastMessageAt: Value(now),
          updatedAt: Value(now),
        ),
      ]);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            keyVaultProvider.overrideWithValue(vault),
            databaseProvider.overrideWithValue(db),
            wsClientProvider.overrideWithValue(ws),
            apiClientProvider.overrideWithValue(api),
            e2eeServiceProvider.overrideWithValue(e2ee),
            chatRepositoryProvider.overrideWithValue(repo),
            skydiveControllerProvider.overrideWith(() => skydiveCtrl),
            authHeadersProvider.overrideWith(
              (_) async => const <String, String>{},
            ),
            authStateProvider.overrideWith(
              () => _TestAuthNotifier(
                const AuthSessionState.authenticated(
                  AuthUserSession(
                    userId: 'u_self',
                    deviceId: 'd_self',
                    username: 'self',
                    displayName: 'Self',
                    identityPubKey: 'pub_self',
                  ),
                ),
              ),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            theme: VoidTheme.dark,
            home: const ChatsListScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Push ChatThreadScreen on top of ChatsListScreen (keeping ChatsListScreen mounted offstage).
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const ChatThreadScreen(conversationId: 'c_focus'),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byKey(
        const ValueKey<String>('chat_composer_text_field'),
      );
      expect(fieldFinder, findsOneWidget);

      await tester.tap(fieldFinder);
      await tester.pump();

      final editable = tester.state<EditableTextState>(
        find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);

      tester.testTextInput.log.clear();

      // Send 2 consecutive messages while ChatsListScreen remains mounted underneath.
      await tester.enterText(fieldFinder, 'Stacked1');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(repo.sentMessages.length, equals(1));
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(
        tester.testTextInput.log.where((c) => c.method == 'TextInput.hide'),
        isEmpty,
      );

      await tester.enterText(fieldFinder, 'Stacked2');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(repo.sentMessages.length, equals(2));
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(
        tester.testTextInput.log.where((c) => c.method == 'TextInput.hide'),
        isEmpty,
      );

      // Tapping outside composer (on message list) still dismisses focus.
      await tester.tap(find.text('Stacked1'));
      await tester.pump();
      expect(editable.widget.focusNode.hasFocus, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(db.close);
    },
  );
}
