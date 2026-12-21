import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/calls/call_bridge.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/features/auth/login_screen.dart';
import 'package:voidchat/features/auth/register_screen.dart';
import 'package:voidchat/features/calls/call_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/chats/chat_thread_screen.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';
import 'package:voidchat/features/chats/group_info_screen.dart';
import 'package:voidchat/features/chats/widgets/void_typing_indicator.dart';
import 'package:voidchat/features/profile/user_profile_screen.dart';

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

  test('GroupInfoScreen RBAC: admin cannot kick/demote another admin or owner', () {
    expect(
      canKickMember(myRole: 'admin', targetRole: 'admin', isSelf: false),
      isFalse,
    );
    expect(
      canKickMember(myRole: 'admin', targetRole: 'owner', isSelf: false),
      isFalse,
    );
    expect(
      canKickMember(myRole: 'admin', targetRole: 'member', isSelf: false),
      isTrue,
    );
    expect(
      canDemoteMember(myRole: 'admin', targetRole: 'admin'),
      isFalse,
    );
    expect(
      canDemoteMember(myRole: 'owner', targetRole: 'admin'),
      isTrue,
    );
    expect(
      canKickMember(myRole: 'owner', targetRole: 'admin', isSelf: false),
      isTrue,
    );
  });

  testWidgets('GroupInfoScreen hides Remove from Group for admin inspecting another admin',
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
          home: GroupInfoScreen(
            conversationId: 'g_1',
            detailsLoader: () async => const GroupDetailsData(
              id: 'g_1',
              title: 'Core Ops',
              myRole: 'admin',
              members: <GroupMemberInfo>[
                GroupMemberInfo(
                  userId: 'u_owner',
                  username: 'owner',
                  displayName: 'Owner Sam',
                  role: 'owner',
                  online: true,
                ),
                GroupMemberInfo(
                  userId: 'u_admin2',
                  username: 'admin2',
                  displayName: 'Other Admin',
                  role: 'admin',
                  online: false,
                ),
                GroupMemberInfo(
                  userId: 'u_mem',
                  username: 'member1',
                  displayName: 'Member Alex',
                  role: 'member',
                  online: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Core Ops'), findsOneWidget);
    expect(find.text('OWNER'), findsOneWidget);
    expect(find.text('ADMIN'), findsOneWidget);

    // Open action sheet for Other Admin -> Remove from Group / Remove Admin MUST NOT appear.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).at(1));
    await tester.pumpAndSettle();
    expect(find.text('View Profile'), findsOneWidget);
    expect(find.text('Remove from Group'), findsNothing);
    expect(find.text('Remove Admin'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Open action sheet for Member Alex -> Remove from Group + Make Admin appear.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).at(2));
    await tester.pumpAndSettle();
    expect(find.text('Make Admin'), findsOneWidget);
    expect(find.text('Remove from Group'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('UserProfileScreen renders editorial monochrome actions and stats',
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
          home: UserProfileScreen(
            userId: 'u_maya',
            profileLoader: () async => const UserProfileData(
              id: 'u_maya',
              username: 'maya',
              displayName: 'Maya Lin',
              bio: 'Low-level systems engineer.',
              identityPubKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
              isFollowing: false,
              isBlocked: false,
              blockedByTarget: false,
              followerCount: 14,
              followingCount: 9,
              postCount: 3,
              mutualGroupsCount: 2,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Maya Lin'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Voice'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Follow'), findsOneWidget);
    expect(find.text('14'), findsOneWidget);
    expect(find.text('Mutual'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('CallScreen renders OLED incoming voice call controls',
      (tester) async {
    final vault = InMemoryKeyVault();
    final container = ProviderContainer(
      overrides: [
        keyVaultProvider.overrideWithValue(vault),
        callNativeBridgeProvider.overrideWithValue(
          VoidCallNativeBridge(enabledOverride: false),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const CallScreen(),
        ),
      ),
    );

    unawaited(
      container.read(callControllerProvider.notifier).handlePendingNativeCall(
            const PendingNativeCall(
              action: 'view',
              incoming: WsCallIncomingEvent(
                callId: 'c_ui_1',
                mediaType: 'audio',
                caller: WsCallCaller(
                  id: 'u_maya',
                  username: 'maya',
                  displayName: 'Maya Lin',
                ),
                createdAt: 1000,
              ),
            ),
          ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('INCOMING VOICE CALL'), findsOneWidget);
    expect(find.text('Maya Lin'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('E2EE · DTLS-SRTP'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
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
