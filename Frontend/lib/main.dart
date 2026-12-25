import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/providers.dart';
import 'app/router.dart';
import 'app/theme/void_theme.dart';
import 'core/calls/call_bridge.dart';
import 'core/calls/group_call_service.dart';
import 'core/calls/webrtc_call_service.dart';
import 'core/network/api_config.dart';
import 'core/permissions/permission_service.dart';
import 'core/skydive/skydive_controller.dart';
import 'features/auth/auth_notifier.dart';
import 'features/auth/permissions_onboarding_sheet.dart';
import 'features/calls/call_screen.dart';
import 'features/calls/group_call_screen.dart';
import 'features/chats/chat_repository.dart';
import 'features/skydive/widgets/void_bot_orb.dart';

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
  bool _serviceConfigured = false;
  bool _onboardingAttempted = false;
  StreamSubscription<PendingNativeCall>? _pendingCallSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pendingCallSub = ref
        .read(callNativeBridgeProvider)
        .pendingCalls
        .listen((pending) => unawaited(_handlePendingNativeCall(pending)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(autoUpdateServiceProvider).onAppStart());
      unawaited(_syncNativeCallBridgeOnResume());
    });
  }

  @override
  void dispose() {
    _pendingCallSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _handlePendingNativeCall(PendingNativeCall pending) async {
    if (!mounted) return;
    var allowAccept = pending.action == 'accept';
    if (allowAccept) {
      final navContext =
          ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (navContext != null && navContext.mounted) {
        if (pending.isVideo) {
          allowAccept =
              await VoidPermissionService.ensureCameraAndMic(navContext);
        } else {
          allowAccept =
              await VoidPermissionService.ensureMicrophone(navContext);
        }
      }
    }
    if (!mounted) return;

    if (pending.isGroup) {
      final ring = pending.groupRing!;
      final mediaType =
          ring.mediaType == 'video' ? CallMediaType.video : CallMediaType.audio;
      final groupCtrl = ref.read(groupCallControllerProvider.notifier);
      if (allowAccept) {
        await groupCtrl.joinGroupCall(
          callId: ring.callId,
          conversationId: ring.conversationId,
          groupTitle: ring.groupTitle,
          mediaType: mediaType,
        );
      } else {
        groupCtrl.showIncomingGroupRing(ring);
      }
      return;
    }

    final effective = allowAccept
        ? pending
        : PendingNativeCall(incoming: pending.incoming, action: 'view');
    await ref
        .read(callControllerProvider.notifier)
        .handlePendingNativeCall(effective);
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
      unawaited(ref.read(wsClientProvider).connect());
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
      await _handlePendingNativeCall(pending);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final updater = ref.read(autoUpdateServiceProvider);
    final bridge = ref.read(callNativeBridgeProvider);
    switch (state) {
      case AppLifecycleState.inactive:
        // System overlays / notification shade should not drop foreground presence.
        unawaited(updater.pause());
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        unawaited(bridge.setUiForeground(false));
        unawaited(updater.pause());
        final inCall = ref.read(callControllerProvider).isActive ||
            ref.read(groupCallControllerProvider).isActive;
        final skydiveActive =
            ref.read(skydiveControllerProvider).isSessionKeepingAlive;
        if (!inCall && !skydiveActive) {
          unawaited(ref.read(wsClientProvider).disconnect());
        }
      case AppLifecycleState.resumed:
        unawaited(_syncNativeCallBridgeOnResume());
        unawaited(updater.resume());
    }
  }

  void _schedulePermissionsOnboarding() {
    if (_onboardingAttempted) return;
    final pendingKey = ref.read(pendingRecoveryKeyProvider);
    if (pendingKey != null && pendingKey.isNotEmpty) return;
    if (!ref.read(authStateProvider).isAuthenticated) return;

    _onboardingAttempted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final navContext =
          ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (navContext != null && navContext.mounted) {
        await maybeShowPermissionsOnboarding(
          navContext,
          keyVault: ref.read(keyVaultProvider),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Keep WS sync controller active whenever authenticated.
    ref.watch(chatSyncControllerProvider);

    ref.listen<String?>(pendingRecoveryKeyProvider, (prev, next) {
      if ((prev?.isNotEmpty ?? false) && (next == null || next.isEmpty)) {
        _schedulePermissionsOnboarding();
      }
    });

    ref.listen<AuthSessionState>(authStateProvider, (prev, next) {
      if (next.isAuthenticated &&
          !(prev?.isAuthenticated ?? false) &&
          !_serviceConfigured) {
        _serviceConfigured = true;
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
          if (mounted) _schedulePermissionsOnboarding();
        });
      } else if (!next.isAuthenticated) {
        _serviceConfigured = false;
        _onboardingAttempted = false;
      }
    });

    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(routerProvider);
    final callState = ref.watch(callControllerProvider);
    final groupCallState = ref.watch(groupCallControllerProvider);
    final skydiveState = ref.watch(skydiveControllerProvider);
    final captureBoundaryKey = ref.watch(skydiveCaptureBoundaryKeyProvider);
    final showCallOverlay = callState.phase != CallPhase.idle;
    final showGroupOverlay =
        !showCallOverlay && groupCallState.phase != GroupCallPhase.idle;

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
            if (child != null)
              RepaintBoundary(
                key: captureBoundaryKey,
                child: child,
              ),
            if (skydiveState.inAppMarks.isNotEmpty)
              SkydiveInAppOverlay(marks: skydiveState.inAppMarks),
            if (showCallOverlay || showGroupOverlay)
              Navigator(
                onGenerateRoute: (_) => PageRouteBuilder<void>(
                  opaque: false,
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                  pageBuilder: (_, _, _) => showCallOverlay
                      ? const CallScreen()
                      : const GroupCallScreen(),
                ),
              ),
          ],
        );
      },
    );
  }
}