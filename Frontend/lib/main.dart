import 'dart:async';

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

class VoidChatApp extends ConsumerStatefulWidget {
  const VoidChatApp({super.key});

  @override
  ConsumerState<VoidChatApp> createState() => _VoidChatAppState();
}

class _VoidChatAppState extends ConsumerState<VoidChatApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Check staged APK installer first, then silently check/download updates.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(autoUpdateServiceProvider).onAppStart());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final updater = ref.read(autoUpdateServiceProvider);
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        unawaited(updater.pause());
      case AppLifecycleState.resumed:
        unawaited(updater.resume());
    }
  }

  @override
  Widget build(BuildContext context) {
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
