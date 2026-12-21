import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../network/ws_client.dart';

/// Parsed pending call handed off from native Android [VoidCallService] /
/// [IncomingCallActivity] when the user taps Accept while the app was closed.
@immutable
class PendingNativeCall {
  const PendingNativeCall({
    required this.incoming,
    required this.action,
  });

  final WsCallIncomingEvent incoming;
  final String action; // 'accept' | 'view'

  static PendingNativeCall? tryParse(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final incoming = WsCallIncomingEvent.fromJson(decoded);
      final action = (decoded['action'] as String?) ?? 'accept';
      return PendingNativeCall(incoming: incoming, action: action);
    } catch (_) {
      return null;
    }
  }
}

/// Token pair synced back from native [VoidCallService] in case the background
/// socket rotated the JWT while Flutter was suspended or killed.
@immutable
class NativeServiceTokens {
  const NativeServiceTokens({
    required this.accessToken,
    required this.refreshToken,
  });

  final String accessToken;
  final String refreshToken;
}

/// Safe wrapper over `MethodChannel('voidchat/calls')`.
///
/// All calls become clean no-ops on non-Android platforms and in unit tests.
class VoidCallNativeBridge {
  VoidCallNativeBridge({bool? enabledOverride})
      : _enabled = enabledOverride ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  static const MethodChannel _channel = MethodChannel('voidchat/calls');

  final bool _enabled;
  final StreamController<PendingNativeCall> _pendingController =
      StreamController<PendingNativeCall>.broadcast();

  Stream<PendingNativeCall> get pendingCalls => _pendingController.stream;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onPendingCall') {
      final raw = call.arguments as String?;
      final parsed = PendingNativeCall.tryParse(raw);
      if (parsed != null && !_pendingController.isClosed) {
        _pendingController.add(parsed);
      }
    }
    return null;
  }

  Future<void> configureService({
    required String baseUrl,
    required String accessToken,
    required String refreshToken,
  }) async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<bool>(
        'configureService',
        <String, dynamic>{
          'baseUrl': baseUrl,
          'accessToken': accessToken,
          'refreshToken': refreshToken,
        },
      );
    } catch (_) {
      // Ignore platform channel failures gracefully.
    }
  }

  Future<void> stopService() async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<bool>('stopService');
    } catch (_) {}
  }

  Future<void> setUiForeground(bool foreground) async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<bool>(
        'setUiForeground',
        <String, dynamic>{'foreground': foreground},
      );
    } catch (_) {}
  }

  Future<PendingNativeCall?> consumePendingCall() async {
    if (!_enabled) return null;
    try {
      final raw = await _channel.invokeMethod<String>('consumePendingCall');
      return PendingNativeCall.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  /// Reads the latest tokens persisted by the native background socket so
  /// Flutter stays aligned after a background refresh-token rotation.
  Future<NativeServiceTokens?> getServiceTokens() async {
    if (!_enabled) return null;
    try {
      final result =
          await _channel.invokeMapMethod<String, dynamic>('getServiceTokens');
      final access = result?['accessToken'] as String?;
      final refresh = result?['refreshToken'] as String?;
      if (access == null ||
          refresh == null ||
          access.isEmpty ||
          refresh.isEmpty) {
        return null;
      }
      return NativeServiceTokens(accessToken: access, refreshToken: refresh);
    } catch (_) {
      return null;
    }
  }

  Future<void> dismissIncomingCall({String? callId}) async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<bool>(
        'dismissIncomingCall',
        <String, dynamic>{'callId': ?callId},
      );
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (_enabled) {
      _channel.setMethodCallHandler(null);
    }
    await _pendingController.close();
  }
}
