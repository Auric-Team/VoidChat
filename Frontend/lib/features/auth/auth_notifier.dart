import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_config.dart';

class PendingRecoveryKeyNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setKey(String key) {
    state = key;
  }

  void clear() {
    state = null;
  }
}

final pendingRecoveryKeyProvider =
    NotifierProvider<PendingRecoveryKeyNotifier, String?>(
  PendingRecoveryKeyNotifier.new,
);

@immutable
class AuthActionState {
  const AuthActionState({
    this.isSubmitting = false,
    this.error,
  });

  final bool isSubmitting;
  final String? error;

  AuthActionState copyWith({
    bool? isSubmitting,
    String? error,
    bool clearError = false,
  }) {
    return AuthActionState(
      isSubmitting: isSubmitting ?? this.isSubmitting,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class AuthFlowNotifier extends Notifier<AuthActionState> {
  @override
  AuthActionState build() => const AuthActionState();

  void clearError() {
    if (state.error != null) {
      state = state.copyWith(clearError: true);
    }
  }

  String _deviceLabel() {
    if (kIsWeb) return 'web-client';
    try {
      return '${Platform.operatingSystem}-device';
    } catch (_) {
      return 'mobile-device';
    }
  }

  Future<bool> register({
    required String username,
    required String displayName,
    required String password,
    String? email,
  }) async {
    state = const AuthActionState(isSubmitting: true);
    try {
      final e2ee = ref.read(e2eeServiceProvider);
      final api = ref.read(apiClientProvider);

      // Ensure fresh local identity + signed prekey + one-time prekeys and
      // create a zero-knowledge password-encrypted backup of the private seeds.
      final bundle = await e2ee.ensureLocalBundle(oneTimePrekeyCount: 20);
      final encryptedKeyBackup = await e2ee.exportEncryptedKeyBackup(password);
      final trimmedEmail = email?.trim();

      final response = await api.post<Map<String, dynamic>>(
        '/api/auth/register',
        data: <String, dynamic>{
          'username': username.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase(),
          'displayName': displayName.trim(),
          'password': password,
          if (trimmedEmail != null && trimmedEmail.isNotEmpty)
            'email': trimmedEmail.toLowerCase(),
          'deviceName': _deviceLabel(),
          'encryptedKeyBackup': encryptedKeyBackup,
          ...bundle.toJson(),
        },
      );

      final data = response.data;
      if (data == null) {
        state = const AuthActionState(error: 'Empty server response.');
        return false;
      }

      final user = data['user'] as Map<String, dynamic>;
      final deviceId = data['deviceId'] as String;
      final accessToken = data['accessToken'] as String;
      final refreshToken = data['refreshToken'] as String;
      final recoveryKey = data['recoveryKey'] as String;

      final session = AuthUserSession(
        userId: user['id'] as String,
        deviceId: deviceId,
        username: user['username'] as String,
        displayName: user['displayName'] as String,
        bio: (user['bio'] as String?) ?? '',
        avatarUrl: user['avatarUrl'] as String?,
        email: user['email'] as String?,
        identityPubKey: user['identityPubKey'] as String,
      );

      // Hold the recovery key gate BEFORE flipping auth state so GoRouter
      // lands directly on /auth/recovery.
      ref.read(pendingRecoveryKeyProvider.notifier).setKey(recoveryKey);
      await ref.read(authStateProvider.notifier).setAuthenticated(
            session: session,
            accessToken: accessToken,
            refreshToken: refreshToken,
          );
      unawaited(
        ref.read(callNativeBridgeProvider).configureService(
              baseUrl: ApiConfig.baseUrl,
              accessToken: accessToken,
              refreshToken: refreshToken,
            ),
      );

      if (ref.mounted) {
        state = const AuthActionState();
      }
      return true;
    } catch (err) {
      if (ref.mounted) {
        state = AuthActionState(
          error: ApiClient.extractErrorMessage(err, fallback: 'Registration failed.'),
        );
      }
      return false;
    }
  }

  Future<bool> login({
    required String username,
    required String password,
  }) async {
    state = const AuthActionState(isSubmitting: true);
    try {
      final e2ee = ref.read(e2eeServiceProvider);
      final api = ref.read(apiClientProvider);

      // Authenticate first so we can inspect encryptedKeyBackup before
      // deciding whether to restore existing private keys or keep local keys.
      final response = await api.post<Map<String, dynamic>>(
        '/api/auth/login',
        data: <String, dynamic>{
          'username': username.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase(),
          'password': password,
          'deviceName': _deviceLabel(),
        },
      );

      final data = response.data;
      if (data == null) {
        state = const AuthActionState(error: 'Empty server response.');
        return false;
      }

      final user = data['user'] as Map<String, dynamic>;
      final deviceId = data['deviceId'] as String;
      final accessToken = data['accessToken'] as String;
      final refreshToken = data['refreshToken'] as String;
      final backupJson = data['encryptedKeyBackup'] as String?;

      // Restore exact Ed25519 + X25519 private keys if a backup exists.
      bool restoredFromBackup = false;
      var effectiveIdentityPubKey = user['identityPubKey'] as String;
      final localBundle = await () async {
        if (backupJson != null && backupJson.isNotEmpty) {
          try {
            final restored = await e2ee.importEncryptedKeyBackup(
              backupJson,
              password,
            );
            restoredFromBackup = true;
            effectiveIdentityPubKey = restored.identityPubKey;
            return restored;
          } catch (_) {
            // Fall through to ensureLocalBundle if backup cannot be decrypted.
          }
        }
        final created = await e2ee.ensureLocalBundle(oneTimePrekeyCount: 20);
        effectiveIdentityPubKey = created.identityPubKey;
        return created;
      }();

      // Save tokens temporarily so authenticated key-bundle / backup sync calls work.
      await ref.read(tokenStoreProvider).saveTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
          );

      // Sync prekey bundle so peers always receive our active X25519 signed prekey.
      try {
        await api.put<Map<String, dynamic>>(
          '/api/auth/keys/bundle',
          data: <String, dynamic>{
            'identityPubKey': localBundle.identityPubKey,
            'signedPrekeyPub': localBundle.signedPrekeyPub,
            'signedPrekeySig': localBundle.signedPrekeySig,
            'oneTimePrekeys': localBundle.oneTimePrekeys,
          },
        );
      } catch (_) {
        // Non-fatal; next online refresh can resync.
      }

      // Legacy account without backup or post-recovery password mismatch:
      // upload a fresh backup encrypted under the active login password.
      if (!restoredFromBackup) {
        try {
          final createdBackup = await e2ee.exportEncryptedKeyBackup(password);
          await api.put<Map<String, dynamic>>(
            '/api/auth/key-backup',
            data: <String, dynamic>{'encryptedKeyBackup': createdBackup},
          );
        } catch (_) {
          // Non-fatal; user still logs in cleanly.
        }
      }

      final session = AuthUserSession(
        userId: user['id'] as String,
        deviceId: deviceId,
        username: user['username'] as String,
        displayName: user['displayName'] as String,
        bio: (user['bio'] as String?) ?? '',
        avatarUrl: user['avatarUrl'] as String?,
        email: user['email'] as String?,
        identityPubKey: effectiveIdentityPubKey,
      );

      ref.read(pendingRecoveryKeyProvider.notifier).clear();
      await ref.read(authStateProvider.notifier).setAuthenticated(
            session: session,
            accessToken: accessToken,
            refreshToken: refreshToken,
          );
      unawaited(
        ref.read(callNativeBridgeProvider).configureService(
              baseUrl: ApiConfig.baseUrl,
              accessToken: accessToken,
              refreshToken: refreshToken,
            ),
      );

      if (ref.mounted) {
        state = const AuthActionState();
      }
      return true;
    } catch (err) {
      if (ref.mounted) {
        state = AuthActionState(
          error: ApiClient.extractErrorMessage(err, fallback: 'Sign in failed.'),
        );
      }
      return false;
    }
  }

  Future<bool> recoverPassword({
    required String username,
    required String recoveryKey,
    required String newPassword,
  }) async {
    state = const AuthActionState(isSubmitting: true);
    try {
      final api = ref.read(apiClientProvider);
      await api.post<Map<String, dynamic>>(
        '/api/auth/recover',
        data: <String, dynamic>{
          'username': username.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase(),
          'recoveryKey': recoveryKey.replaceAll(RegExp(r'\s+'), '').toLowerCase(),
          'newPassword': newPassword,
        },
      );
      if (ref.mounted) {
        state = const AuthActionState();
      }
      return true;
    } catch (err) {
      if (ref.mounted) {
        state = AuthActionState(
          error: ApiClient.extractErrorMessage(err, fallback: 'Account recovery failed.'),
        );
      }
      return false;
    }
  }

  Future<void> signOut() async {
    ref.read(pendingRecoveryKeyProvider.notifier).clear();
    await ref.read(callNativeBridgeProvider).stopService();
    await ref.read(authStateProvider.notifier).clear(wipeLocalData: true);
    if (ref.mounted) {
      state = const AuthActionState();
    }
  }
}

final authFlowProvider = NotifierProvider<AuthFlowNotifier, AuthActionState>(
  AuthFlowNotifier.new,
);
