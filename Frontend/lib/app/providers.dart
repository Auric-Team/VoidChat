import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/calls/call_bridge.dart';
import '../core/calls/group_call_service.dart';
import '../core/calls/webrtc_call_service.dart';
import '../core/crypto/e2ee_service.dart';
import '../core/db/app_database.dart';
import '../core/media/media_compressor.dart';
import '../core/network/api_client.dart';
import '../core/network/api_config.dart';
import '../core/network/ws_client.dart';
import '../core/update/auto_update_service.dart';

enum AuthStatus { loading, unauthenticated, authenticated }

@immutable
class AuthUserSession {
  const AuthUserSession({
    required this.userId,
    required this.deviceId,
    required this.username,
    required this.displayName,
    required this.identityPubKey,
    this.bio = '',
    this.avatarUrl,
    this.email,
  });

  final String userId;
  final String deviceId;
  final String username;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final String? email;
  final String identityPubKey;

  AuthUserSession copyWith({
    String? displayName,
    String? bio,
    String? avatarUrl,
    String? email,
    bool clearAvatarUrl = false,
  }) {
    return AuthUserSession(
      userId: userId,
      deviceId: deviceId,
      username: username,
      displayName: displayName ?? this.displayName,
      bio: bio ?? this.bio,
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
      email: email ?? this.email,
      identityPubKey: identityPubKey,
    );
  }

  factory AuthUserSession.fromDb(LocalSessionData row) {
    return AuthUserSession(
      userId: row.userId,
      deviceId: row.deviceId,
      username: row.username,
      displayName: row.displayName,
      bio: row.bio,
      avatarUrl: row.avatarUrl,
      email: row.email,
      identityPubKey: row.identityPubKey,
    );
  }
}

@immutable
class AuthSessionState {
  const AuthSessionState({
    required this.status,
    this.session,
  });

  const AuthSessionState.loading() : this(status: AuthStatus.loading);
  const AuthSessionState.unauthenticated()
      : this(status: AuthStatus.unauthenticated);
  const AuthSessionState.authenticated(AuthUserSession session)
      : this(status: AuthStatus.authenticated, session: session);

  final AuthStatus status;
  final AuthUserSession? session;

  bool get isAuthenticated =>
      status == AuthStatus.authenticated && session != null;
}

class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const String _prefKey = 'voidchat.ui.theme_mode';

  @override
  ThemeMode build() {
    unawaited(_loadSaved());
    return ThemeMode.dark;
  }

  Future<void> _loadSaved() async {
    final raw = await ref.read(keyVaultProvider).read(_prefKey);
    if (!ref.mounted || raw == null) return;
    final parsed = switch (raw) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
    state = parsed;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    final value = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
      ThemeMode.dark => 'dark',
    };
    await ref.read(keyVaultProvider).write(_prefKey, value);
  }
}

class AuthStateNotifier extends Notifier<AuthSessionState> {
  @override
  AuthSessionState build() {
    unawaited(hydrate());
    return const AuthSessionState.loading();
  }

  /// Restores persisted session metadata from Drift if a token exists in [KeyVault].
  Future<void> hydrate() async {
    try {
      final db = ref.read(databaseProvider);
      final tokenStore = ref.read(tokenStoreProvider);

      final refreshToken = await tokenStore.getRefreshToken();
      final row = await db.getSession();

      if (!ref.mounted) return;
      if (refreshToken == null || refreshToken.isEmpty || row == null) {
        state = const AuthSessionState.unauthenticated();
        return;
      }

      state = AuthSessionState.authenticated(AuthUserSession.fromDb(row));
      unawaited(ref.read(wsClientProvider).connect());
    } catch (_) {
      if (ref.mounted) {
        state = const AuthSessionState.unauthenticated();
      }
    }
  }

  /// Persists session metadata + starts the WebSocket connection.
  Future<void> setAuthenticated({
    required AuthUserSession session,
    required String accessToken,
    required String refreshToken,
  }) async {
    await ref.read(tokenStoreProvider).saveTokens(
          accessToken: accessToken,
          refreshToken: refreshToken,
        );
    await ref.read(databaseProvider).saveSession(
          LocalSessionCompanion(
            userId: Value(session.userId),
            deviceId: Value(session.deviceId),
            username: Value(session.username),
            displayName: Value(session.displayName),
            bio: Value(session.bio),
            avatarUrl: Value(session.avatarUrl),
            email: Value(session.email),
            identityPubKey: Value(session.identityPubKey),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
    if (!ref.mounted) return;
    state = AuthSessionState.authenticated(session);
    unawaited(ref.read(wsClientProvider).connect());
  }

  /// Updates the cached profile metadata after PATCH `/api/users/me`.
  Future<void> updateUser(AuthUserSession updated) async {
    await ref.read(databaseProvider).saveSession(
          LocalSessionCompanion(
            userId: Value(updated.userId),
            deviceId: Value(updated.deviceId),
            username: Value(updated.username),
            displayName: Value(updated.displayName),
            bio: Value(updated.bio),
            avatarUrl: Value(updated.avatarUrl),
            email: Value(updated.email),
            identityPubKey: Value(updated.identityPubKey),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
    if (ref.mounted) {
      state = AuthSessionState.authenticated(updated);
    }
  }

  /// Disconnects WS and transitions to unauthenticated state.
  /// Pass [wipeLocalData] = true on explicit sign-out to clear keys & DB.
  Future<void> clear({bool wipeLocalData = false}) async {
    await ref.read(wsClientProvider).disconnect();
    await ref.read(tokenStoreProvider).clearTokens();
    if (wipeLocalData) {
      await ref.read(e2eeServiceProvider).wipeKeys();
      await ref.read(databaseProvider).wipeAll();
    } else {
      await ref.read(databaseProvider).clearSession();
    }
    if (ref.mounted) {
      state = const AuthSessionState.unauthenticated();
    }
  }
}

final keyVaultProvider = Provider<KeyVault>((ref) {
  return SecureKeyVault();
});

final tokenStoreProvider = Provider<TokenStore>((ref) {
  return TokenStore(ref.watch(keyVaultProvider));
});

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    unawaited(db.close());
  });
  return db;
});

final e2eeServiceProvider = Provider<E2eeService>((ref) {
  return E2eeService(vault: ref.watch(keyVaultProvider));
});

final mediaCompressorProvider = Provider<MediaCompressor>((ref) {
  return const MediaCompressor();
});

final apiClientProvider = Provider<ApiClient>((ref) {
  final tokenStore = ref.watch(tokenStoreProvider);
  return ApiClient(
    tokenStore: tokenStore,
    onTokenRefreshed: () {
      if (!ref.mounted) return;
      ref.invalidate(authHeadersProvider);
      unawaited(() async {
        final access = await tokenStore.getAccessToken();
        final refresh = await tokenStore.getRefreshToken();
        if (access != null &&
            refresh != null &&
            access.isNotEmpty &&
            refresh.isNotEmpty &&
            ref.mounted) {
          await ref.read(callNativeBridgeProvider).configureService(
                baseUrl: ApiConfig.baseUrl,
                accessToken: access,
                refreshToken: refresh,
              );
        }
      }());
    },
    onSessionExpired: () {
      unawaited(ref.read(authStateProvider.notifier).clear(wipeLocalData: false));
    },
  );
});

final wsClientProvider = Provider<WsClient>((ref) {
  final tokenStore = ref.watch(tokenStoreProvider);
  final client = WsClient(
    tokenProvider: tokenStore.getAccessToken,
    onBeforeReconnect: (attempt) async {
      final existing = await tokenStore.getAccessToken();
      if (existing == null || existing.isEmpty || attempt >= 1) {
        await ref.read(apiClientProvider).refreshTokensNow();
      }
    },
  );
  ref.onDispose(() {
    unawaited(client.dispose());
  });
  return client;
});

final wsStatusProvider = StreamProvider<WsConnectionStatus>((ref) {
  final client = ref.watch(wsClientProvider);
  return Stream<WsConnectionStatus>.value(client.status).asyncExpand(
    (initial) async* {
      yield initial;
      yield* client.statusStream;
    },
  );
});

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

final authStateProvider = NotifierProvider<AuthStateNotifier, AuthSessionState>(
  AuthStateNotifier.new,
);

/// Bearer header map for authenticated [VoidAvatar] and [VoidNetworkImage] fetches.
final authHeadersProvider = FutureProvider<Map<String, String>>((ref) async {
  final auth = ref.watch(authStateProvider);
  if (!auth.isAuthenticated) return const <String, String>{};
  final token = await ref.read(tokenStoreProvider).getAccessToken();
  if (token == null || token.isEmpty) return const <String, String>{};
  return <String, String>{'Authorization': 'Bearer $token'};
});

final autoUpdateServiceProvider = Provider<AutoUpdateService>((ref) {
  return AutoUpdateService(
    keyVault: ref.watch(keyVaultProvider),
  );
});

final callNativeBridgeProvider = Provider<VoidCallNativeBridge>((ref) {
  final bridge = VoidCallNativeBridge();
  ref.onDispose(() {
    unawaited(bridge.dispose());
  });
  return bridge;
});

/// Factory provider for [WebRtcCallDriver]; override in unit tests.
final webRtcDriverProvider = Provider<WebRtcCallDriver Function()>((ref) {
  return DefaultWebRtcCallDriver.new;
});

/// Fetches ephemeral Coturn STUN/TURN credentials from `/api/calls/ice-servers`.
final callIceServersFetcherProvider = Provider<IceServersFetcher>((ref) {
  return () async {
    final response =
        await ref.read(apiClientProvider).get<Map<String, dynamic>>(
              '/api/calls/ice-servers',
            );
    final rawList = response.data?['iceServers'];
    if (rawList is! List) return const <Map<String, dynamic>>[];
    return rawList
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
  };
});

final callControllerProvider = NotifierProvider<CallController, CallState>(
  CallController.new,
);

final groupCallControllerProvider =
    NotifierProvider<GroupCallController, GroupCallState>(
  GroupCallController.new,
);
