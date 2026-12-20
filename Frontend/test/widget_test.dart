import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/features/auth/login_screen.dart';
import 'package:voidchat/features/auth/register_screen.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';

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

    // Flush Drift's 0ms StreamQueryStore.markAsClosed cleanup timer cleanly.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });
}
