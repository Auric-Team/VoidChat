import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/providers.dart';
import 'app/router.dart';
import 'app/theme/void_theme.dart';
import 'core/calls/call_bridge.dart';
import 'core/calls/webrtc_call_service.dart';
import 'core/network/api_config.dart';
import 'core/permissions/permission_service.dart';
import 'features/calls/call_screen.dart';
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
  bool _notificationsRequested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(autoUpdateServiceProvider).onAppStart());
      unawaited(_syncNativeCallBridgeOnResume());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _syncNativeCallBridgeOnResume() async {
    final bridge = ref.read(callNativeBridgeProvider);
    final tokenStore = ref.read(tokenStoreProvider);

    // Pull tokens rotated by the native Android background WS first so
    // Flutter never triggers refresh-token reuse revocation.
    final rotated = await bridge.getServiceTokens();
    if (rotated != null) {
      await tokenStore.saveTokens(
        accessToken: rotated.accessToken,
        refreshToken: rotated.refreshToken,
      );
      ref.invalidate(authHeadersProvider);
    }

    await bridge.setUiForeground(true);

    final auth = ref.read(authStateProvider);
    if (auth.isAuthenticated) {
      final access = await tokenStore.getAccessToken();
      final refresh = await tokenStore.getRefreshToken();
      if (access != null &&
          refresh != null &&
          access.isNotEmpty &&
          refresh.isNotEmpty) {
        await bridge.configureService(
          baseUrl: ApiConfig.baseUrl,
          accessToken: access,
          refreshToken: refresh,
        );
      }
    }

    final pending = await bridge.consumePendingCall();
    if (pending != null && mounted) {
      if (pending.action == 'accept') {
        final navContext =
            ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
        if (navContext != null && navContext.mounted) {
          final isVideo = pending.incoming.mediaType == 'video';
          final bool granted;
          if (isVideo) {
            granted = await VoidPermissionService.ensureCameraAndMic(navContext);
          } else {
            granted = await VoidPermissionService.ensureMicrophone(navContext);
          }
          if (!granted) {
            // Still surface the incoming call screen so the user can retry or decline.
            await ref.read(callControllerProvider.notifier).handlePendingNativeCall(
                  PendingNativeCall(incoming: pending.incoming, action: 'view'),
                );
            return;
          }
        }
      }
      if (mounted) {
        await ref
            .read(callControllerProvider.notifier)
            .handlePendingNativeCall(pending);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final updater = ref.read(autoUpdateServiceProvider);
    final bridge = ref.read(callNativeBridgeProvider);
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        unawaited(bridge.setUiForeground(false));
        unawaited(updater.pause());
      case AppLifecycleState.resumed:
        unawaited(_syncNativeCallBridgeOnResume());
        unawaited(updater.resume());
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep WS sync controller active whenever authenticated.
    ref.watch(chatSyncControllerProvider);

    ref.listen<AuthSessionState>(authStateProvider, (prev, next) {
      if (next.isAuthenticated &&
          !(prev?.isAuthenticated ?? false) &&
          !_notificationsRequested) {
        _notificationsRequested = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          final tokenStore = ref.read(tokenStoreProvider);
          final access = await tokenStore.getAccessToken();
          final refresh = await tokenStore.getRefreshToken();
          if (access != null &&
              refresh != null &&
              access.isNotEmpty &&
              refresh.isNotEmpty) {
            await ref.read(callNativeBridgeProvider).configureService(
                  baseUrl: ApiConfig.baseUrl,
                  accessToken: access,
                  refreshToken: refresh,
                );
          }
          final navContext =
              ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
          if (navContext != null && navContext.mounted) {
            await VoidPermissionService.ensureNotifications(navContext);
          }
        });
      } else if (!next.isAuthenticated) {
        _notificationsRequested = false;
      }
    });

    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(routerProvider);
    final callState = ref.watch(callControllerProvider);

    return MaterialApp.router(
      title: 'VoidChat',
      debugShowCheckedModeBanner: false,
      theme: VoidTheme.light,
      darkTheme: VoidTheme.dark,
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        return Stack(
          fit: StackFit.expand,
          children: [
            ?child,
            if (callState.phase != CallPhase.idle)
              Navigator(
                onGenerateRoute: (_) => PageRouteBuilder<void>(
                  opaque: false,
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                  pageBuilder: (_, _, _) => const CallScreen(),
                ),
              ),
          ],
        );
      },
    );
  }
}
