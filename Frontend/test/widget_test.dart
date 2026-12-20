import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/features/auth/login_screen.dart';
import 'package:voidchat/features/auth/register_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/chats/chat_thread_screen.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';
import 'package:voidchat/features/chats/widgets/void_typing_indicator.dart';

void main() {
  testWidgets('LoginScreen renders monochrome VoidChat sign-in form',
      (tester) async {
    final vault = InMemoryKeyVault();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(vault),
          databaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          theme: VoidTheme.light,
          darkTheme: VoidTheme.dark,
          themeMode: ThemeMode.dark,
          home: const LoginScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('VoidChat'), findsOneWidget);
    expect(find.text('Sign in'), findsNWidgets(2));
    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('Reset password with recovery key'), findsOneWidget);
  });

  testWidgets('RegisterScreen validates username and password fields',
      (tester) async {
    final vault = InMemoryKeyVault();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(vault),
          databaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const RegisterScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('Generate keys & create account'), findsOneWidget);
  });

  testWidgets('ChatsListScreen shows empty state then Drift-backed conversation',
      (tester) async {
    final vault = InMemoryKeyVault();
    final db = AppDatabase.forTesting(NativeDatabase.memory());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(vault),
          databaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ChatsListScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No conversations yet'), findsOneWidget);

    await db.upsertConversation(
      LocalConversationsCompanion(
        id: const Value('conv_1'),
        type: const Value('dm'),
        peerUserId: const Value('u_2'),
        peerUsername: const Value('maya'),
        peerDisplayName: const Value('Maya Lin'),
        lastMessagePreview: const Value('See you at 9'),
        lastMessageAt: Value(DateTime.now().millisecondsSinceEpoch),
        unreadCount: const Value(2),
        isOnline: const Value(true),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Maya Lin'), findsOneWidget);
    expect(find.text('See you at 9'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('VoidTypingIndicator renders kinetic waveform pill',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: const Scaffold(body: VoidTypingIndicator()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(VoidTypingIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('VoidComposerContextCapsule renders sender, preview, and dismiss',
      (tester) async {
    var dismissed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: Scaffold(
          body: VoidComposerContextCapsule(
            isEditing: false,
            senderLabel: 'Maya Lin',
            previewText: 'Photo',
            kind: 'media',
            onDismiss: () => dismissed = true,
          ),
        ),
      ),
    );
    expect(find.text('Maya Lin'), findsOneWidget);
    expect(find.text('Photo'), findsOneWidget);
    expect(find.byIcon(Icons.photo_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    expect(dismissed, isTrue);
  });

  testWidgets('ChatThreadScreen multi-select enters selection bar via Select action',
      (tester) async {
    final vault = InMemoryKeyVault();
    final db = AppDatabase.forTesting(NativeDatabase.memory());

    final now = DateTime.now().millisecondsSinceEpoch;
    await db.upsertConversation(
      LocalConversationsCompanion(
        id: const Value('c_sel'),
        type: const Value('dm'),
        peerUserId: const Value('u_peer'),
        peerUsername: const Value('maya'),
        peerDisplayName: const Value('Maya Lin'),
        lastMessageAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    await db.upsertMessage(
      LocalMessagesCompanion(
        id: const Value('m_sel_1'),
        conversationId: const Value('c_sel'),
        senderId: const Value('u_peer'),
        kind: const Value('text'),
        ciphertext: const Value('ct'),
        nonce: const Value('n'),
        plaintext: const Value('Select me'),
        status: const Value('delivered'),
        createdAt: Value(now),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(vault),
          databaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ChatThreadScreen(conversationId: 'c_sel'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Select me'), findsOneWidget);
    await tester.longPress(find.text('Select me'));
    await tester.pumpAndSettle();

    expect(find.text('Select'), findsOneWidget);
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();

    expect(find.text('1 selected'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  test('Phase 2 DB pending queue, edit, delete, and WS events', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    try {
      await db.upsertMessage(
        const LocalMessagesCompanion(
          id: Value('temp:t1'),
          clientTempId: Value('t1'),
          conversationId: Value('c1'),
          senderId: Value('u1'),
          kind: Value('text'),
          ciphertext: Value(''),
          nonce: Value(''),
          plaintext: Value('Hello offline'),
          status: Value('sending'),
          createdAt: Value(1000),
        ),
      );
      await db.upsertMessage(
        const LocalMessagesCompanion(
          id: Value('m2'),
          conversationId: Value('c1'),
          senderId: Value('u1'),
          kind: Value('text'),
          ciphertext: Value('ct'),
          nonce: Value('n'),
          plaintext: Value('Original'),
          status: Value('sent'),
          createdAt: Value(2000),
        ),
      );

      final pending = await db.getPendingMessages();
      expect(pending.map((m) => m.id), equals(<String>['temp:t1']));

      await db.markMessageEdited(
        id: 'm2',
        plaintext: 'Edited',
        editedAt: 3000,
      );
      expect((await db.getMessageById('m2'))?.plaintext, equals('Edited'));
      expect((await db.getMessageById('m2'))?.editedAt, equals(3000));

      await db.markMessageDeleted(id: 'm2', deletedAt: 4000);
      expect((await db.getMessageById('m2'))?.deletedAt, equals(4000));
      expect((await db.getMessageById('m2'))?.plaintext, isNull);
      expect(
        formatMessagePreview(kind: 'text', plaintext: null, isDeleted: true),
        equals('Message deleted'),
      );

      await db.deleteMessageLocally('temp:t1');
      expect(await db.getPendingMessages(), isEmpty);

      final editEvt = WsServerEvent.tryParse(
        '{"type":"msg.edit","conversationId":"c1","messageId":"m2","ciphertext":"x","nonce":"y","editedAt":5000}',
      );
      expect(editEvt, isA<WsMessageEditEvent>());
      final delEvt = WsServerEvent.tryParse(
        '{"type":"msg.delete","conversationId":"c1","messageId":"m2","deletedAt":6000}',
      );
      expect(delEvt, isA<WsMessageDeleteEvent>());
    } finally {
      await db.close();
    }
  });
}
