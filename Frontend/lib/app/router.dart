import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/auth/auth_notifier.dart';
import '../features/auth/login_screen.dart';
import '../features/auth/recover_password_screen.dart';
import '../features/auth/recovery_key_screen.dart';
import '../features/auth/register_screen.dart';
import '../features/calls/call_history_screen.dart';
import '../features/camera/camera_tab_screen.dart';
import '../features/chats/chat_thread_screen.dart';
import '../features/chats/chats_list_screen.dart';
import '../features/chats/group_info_screen.dart';
import '../features/chats/new_chat_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/profile/user_profile_screen.dart';
import '../features/skydive/skydive_screen.dart';
import '../features/stories_feed/stories_feed_screen.dart';
import 'providers.dart';
import 'theme/void_colors.dart';

class ActiveTabIndexNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void setIndex(int index) {
    if (state != index) state = index;
  }
}

final activeTabIndexProvider = NotifierProvider<ActiveTabIndexNotifier, int>(
  ActiveTabIndexNotifier.new,
);

class _RouterRefreshListenable extends ChangeNotifier {
  _RouterRefreshListenable(Ref ref) {
    ref.listen<AuthSessionState>(authStateProvider, (_, _) => notifyListeners());
    ref.listen<String?>(pendingRecoveryKeyProvider, (_, _) => notifyListeners());
  }
}

void _clearRouteFocus() {
  FocusManager.instance.primaryFocus?.unfocus();
  SystemChannels.textInput.invokeMethod<void>('TextInput.hide').catchError(
    (_) {},
  );
}

class _VoidFocusCleanupObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _clearRouteFocus();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _clearRouteFocus();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _clearRouteFocus();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _clearRouteFocus();
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refreshListenable = _RouterRefreshListenable(ref);
  ref.onDispose(refreshListenable.dispose);

  return GoRouter(
    initialLocation: '/chats',
    refreshListenable: refreshListenable,
    observers: <NavigatorObserver>[_VoidFocusCleanupObserver()],
    redirect: (context, state) {
      final auth = ref.read(authStateProvider);
      final pendingRecovery = ref.read(pendingRecoveryKeyProvider);
      final loc = state.matchedLocation;

      if (auth.status == AuthStatus.loading) {
        return loc == '/splash' ? null : '/splash';
      }

      final onAuthRoute = loc.startsWith('/auth');
      if (!auth.isAuthenticated) {
        if (loc == '/splash') return '/auth/login';
        if (loc == '/auth/recovery') return '/auth/login';
        return onAuthRoute ? null : '/auth/login';
      }

      // Mandatory one-time recovery key gate after registration.
      if (pendingRecovery != null && pendingRecovery.isNotEmpty) {
        return loc == '/auth/recovery' ? null : '/auth/recovery';
      }

      if (onAuthRoute || loc == '/splash') {
        return '/chats';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (_, _) => const _SplashScreen(),
      ),
      GoRoute(
        path: '/auth/login',
        builder: (_, _) => const LoginScreen(),
      ),
      GoRoute(
        path: '/auth/register',
        builder: (_, _) => const RegisterScreen(),
      ),
      GoRoute(
        path: '/auth/recover',
        builder: (_, _) => const RecoverPasswordScreen(),
      ),
      GoRoute(
        path: '/auth/recovery',
        builder: (_, _) => const RecoveryKeyScreen(),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return _VoidShellScaffold(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/chats',
                builder: (_, _) => const ChatsListScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/feed',
                builder: (_, _) => const StoriesFeedScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/camera',
                builder: (_, _) => const CameraTabScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (_, _) => const ProfileScreen(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/skydive',
        builder: (_, state) => SkydiveScreen(
          autoVoice: state.uri.queryParameters['voice'] == '1',
        ),
      ),
      GoRoute(
        path: '/calls/history',
        builder: (_, _) => const CallHistoryScreen(),
      ),
      GoRoute(
        path: '/new-chat',
        builder: (_, _) => const NewChatScreen(),
      ),
      GoRoute(
        path: '/chat/:conversationId',
        builder: (_, state) => ChatThreadScreen(
          conversationId: state.pathParameters['conversationId']!,
        ),
      ),
      GoRoute(
        path: '/group/:conversationId',
        builder: (_, state) => GroupInfoScreen(
          conversationId: state.pathParameters['conversationId']!,
        ),
      ),
      GoRoute(
        path: '/user/:userId',
        builder: (_, state) => UserProfileScreen(
          userId: state.pathParameters['userId']!,
        ),
      ),
    ],
  );
});

class _VoidShellScaffold extends ConsumerWidget {
  const _VoidShellScaffold({required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final currentIdx = navigationShell.currentIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (ref.read(activeTabIndexProvider) != currentIdx) {
        ref.read(activeTabIndexProvider.notifier).setIndex(currentIdx);
      }
    });

    const items = <({IconData icon, IconData activeIcon, String label})>[
      (
        icon: Icons.chat_bubble_outline_rounded,
        activeIcon: Icons.chat_bubble_rounded,
        label: 'Chats',
      ),
      (
        icon: Icons.grid_view_outlined,
        activeIcon: Icons.grid_view_rounded,
        label: 'Feed',
      ),
      (
        icon: Icons.camera_outlined,
        activeIcon: Icons.camera_rounded,
        label: 'Camera',
      ),
      (
        icon: Icons.person_outline_rounded,
        activeIcon: Icons.person_rounded,
        label: 'Profile',
      ),
    ];

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: navigationShell,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: c.canvas,
          border: Border(top: BorderSide(color: c.border, width: 1)),
        ),
        child: SafeArea(
          top: false,
          maintainBottomViewPadding: true,
          child: SizedBox(
            height: 60,
            child: Row(
              children: List<Widget>.generate(items.length, (index) {
                final item = items[index];
                final selected = index == currentIdx;
                return Expanded(
                  child: InkWell(
                    onTap: () {
                      _clearRouteFocus();
                      ref.read(activeTabIndexProvider.notifier).setIndex(index);
                      navigationShell.goBranch(
                        index,
                        initialLocation: index == currentIdx,
                      );
                    },
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: selected ? c.surface2 : Colors.transparent,
                            borderRadius: BorderRadius.circular(999),
                            border: selected
                                ? Border.all(color: c.borderStrong, width: 1)
                                : null,
                          ),
                          child: Icon(
                            selected ? item.activeIcon : item.icon,
                            size: 20,
                            color: selected ? c.inkPrimary : c.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.label,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                            letterSpacing: 0.1,
                            color: selected ? c.inkPrimary : c.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Scaffold(
      body: Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            valueColor: AlwaysStoppedAnimation<Color>(c.inkSecondary),
          ),
        ),
      ),
    );
  }
}
