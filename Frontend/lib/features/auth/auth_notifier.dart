import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/network/api_client.dart';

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

      // Ensure fresh local identity + signed prekey + one-time prekeys.
      final bundle = await e2ee.ensureLocalBundle(oneTimePrekeyCount: 20);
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
      final bundle = await e2ee.ensureLocalBundle(oneTimePrekeyCount: 20);

      final response = await api.post<Map<String, dynamic>>(
        '/api/auth/login',
        data: <String, dynamic>{
          'username': username.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase(),
          'password': password,
          'deviceName': _deviceLabel(),
          'identityPubKey': bundle.identityPubKey,
          'signedPrekeyPub': bundle.signedPrekeyPub,
          'signedPrekeySig': bundle.signedPrekeySig,
          'oneTimePrekeys': bundle.oneTimePrekeys,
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

      ref.read(pendingRecoveryKeyProvider.notifier).clear();
      await ref.read(authStateProvider.notifier).setAuthenticated(
            session: session,
            accessToken: accessToken,
            refreshToken: refreshToken,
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
    await ref.read(authStateProvider.notifier).clear(wipeLocalData: true);
    if (ref.mounted) {
      state = const AuthActionState();
    }
  }
}

final authFlowProvider = NotifierProvider<AuthFlowNotifier, AuthActionState>(
  AuthFlowNotifier.new,
);
