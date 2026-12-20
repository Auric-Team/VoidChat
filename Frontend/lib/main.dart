import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/providers.dart';
import 'app/router.dart';
import 'app/theme/void_theme.dart';
import 'features/chats/chat_repository.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const ProviderScope(
      child: VoidChatApp(),
    ),
  );
}

class VoidChatApp extends ConsumerWidget {
  const VoidChatApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keep WS sync controller active whenever authenticated.
    ref.watch(chatSyncControllerProvider);

    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: 'VoidChat',
      debugShowCheckedModeBanner: false,
      theme: VoidTheme.light,
      darkTheme: VoidTheme.dark,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
