import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;

class SkydiveNativeStatus {
  const SkydiveNativeStatus({
    required this.platform,
    required this.sdkInt,
    required this.accessibilityConnected,
    required this.supportsScreenshot,
    this.componentName = '',
    this.packageName = '',
  });

  final String platform;
  final int sdkInt;
  final bool accessibilityConnected;
  final bool supportsScreenshot;
  final String componentName;
  final String packageName;

  bool get isAndroid => platform == 'android';
  bool get supportsRestrictedSettingsHint => isAndroid && sdkInt >= 33;

  static const SkydiveNativeStatus unsupported = SkydiveNativeStatus(
    platform: 'other',
    sdkInt: 0,
    accessibilityConnected: false,
    supportsScreenshot: false,
  );
}

class SkydiveAxElement {
  const SkydiveAxElement({
    required this.n,
    required this.role,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.title,
    this.label,
    this.placeholder,
    this.id,
    this.value,
    this.enabled = true,
  });

  final int n;
  final String role;
  final int x;
  final int y;
  final int w;
  final int h;
  final String? title;
  final String? label;
  final String? placeholder;
  final String? id;
  final String? value;
  final bool enabled;

  String get displayText {
    for (final s in [title, label, placeholder, value, id]) {
      if (s != null && s.trim().isNotEmpty) return s.trim();
    }
    return role;
  }

  Map<String, dynamic> toProtocolJson() {
    final map = <String, dynamic>{
      'n': n,
      'role': role,
      'enabled': enabled,
      'x': x,
      'y': y,
      'w': w,
      'h': h,
    };
    if (title != null && title!.isNotEmpty) map['title'] = title;
    if (label != null && label!.isNotEmpty) map['label'] = label;
    if (placeholder != null && placeholder!.isNotEmpty) {
      map['placeholder'] = placeholder;
    }
    if (id != null && id!.isNotEmpty) map['id'] = id;
    if (value != null && value!.isNotEmpty) map['value'] = value;
    return map;
  }

  factory SkydiveAxElement.fromMap(Map<Object?, Object?> raw) {
    return SkydiveAxElement(
      n: (raw['n'] as num?)?.toInt() ?? 1,
      role: (raw['role'] as String?) ?? 'view',
      x: (raw['x'] as num?)?.toInt() ?? 0,
      y: (raw['y'] as num?)?.toInt() ?? 0,
      w: (raw['w'] as num?)?.toInt() ?? 1,
      h: (raw['h'] as num?)?.toInt() ?? 1,
      title: raw['title'] as String?,
      label: raw['label'] as String?,
      placeholder: raw['placeholder'] as String?,
      id: raw['id'] as String?,
      value: raw['value'] as String?,
      enabled: raw['enabled'] as bool? ?? true,
    );
  }
}

class SkydiveCaptureResult {
  const SkydiveCaptureResult({
    required this.ok,
    this.jpegBytes,
    this.width = 0,
    this.height = 0,
    this.physWidth = 1080,
    this.physHeight = 2400,
    this.frontmostPackage,
    this.frontmostApp,
    this.elements = const <SkydiveAxElement>[],
    this.secureBlocked = false,
    this.error,
  });

  final bool ok;
  final Uint8List? jpegBytes;
  final int width;
  final int height;
  final int physWidth;
  final int physHeight;
  final String? frontmostPackage;
  final String? frontmostApp;
  final List<SkydiveAxElement> elements;
  final bool secureBlocked;
  final String? error;
}

class SkydiveAxSnapshot {
  const SkydiveAxSnapshot({
    this.elements = const <SkydiveAxElement>[],
    this.physWidth = 1080,
    this.physHeight = 2400,
    this.frameWidth = 0,
    this.frameHeight = 0,
    this.frontmostPackage,
    this.frontmostApp,
  });

  final List<SkydiveAxElement> elements;
  final int physWidth;
  final int physHeight;
  final int frameWidth;
  final int frameHeight;
  final String? frontmostPackage;
  final String? frontmostApp;
}

class SkydiveNativeEvent {
  const SkydiveNativeEvent({
    required this.event,
    this.connected,
    this.confirmId,
    this.approved,
    this.scope,
    this.source,
  });

  final String event;
  final bool? connected;
  final String? confirmId;
  final bool? approved;
  final String? scope;
  final String? source;
}

/// Cross-platform native bridge for VoidChat Skydive.
///
/// - On Android: connects to `VoidSkydiveAccessibilityService`,
///   `VoidSkydiveForegroundService`, and `VoidSkydiveAudioPlayer`.
/// - On iOS / desktop / tests: falls back gracefully to Flutter
///   `RepaintBoundary` capture and in-app navigation/guides.
class SkydiveNativeBridge {
  SkydiveNativeBridge({
    GlobalKey? captureBoundaryKey,
  }) : _captureBoundaryKey = captureBoundaryKey;

  static const MethodChannel _channel = MethodChannel('voidchat/skydive');
  static const EventChannel _eventsChannel =
      EventChannel('voidchat/skydive_events');
  static const MethodChannel _audioChannel =
      MethodChannel('voidchat/skydive_audio');

  final GlobalKey? _captureBoundaryKey;
  final StreamController<SkydiveNativeEvent> _eventController =
      StreamController<SkydiveNativeEvent>.broadcast();
  StreamSubscription<dynamic>? _nativeEventSub;

  Stream<SkydiveNativeEvent> get events => _eventController.stream;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  void startListening() {
    if (!_isAndroid || _nativeEventSub != null) return;
    try {
      _nativeEventSub = _eventsChannel.receiveBroadcastStream().listen(
        (dynamic raw) {
          if (raw is! Map) return;
          final event = (raw['event'] as String?) ?? '';
          if (event.isEmpty) return;
          _eventController.add(
            SkydiveNativeEvent(
              event: event,
              connected: raw['connected'] as bool?,
              confirmId: raw['confirmId'] as String?,
              approved: raw['approved'] as bool?,
              scope: raw['scope'] as String?,
              source: raw['source'] as String?,
            ),
          );
        },
        onError: (_) {},
      );
    } catch (_) {
      // Non-Android / unit test environment without platform channel.
    }
  }

  Future<SkydiveNativeStatus> getStatus() async {
    if (!_isAndroid) {
      return SkydiveNativeStatus(
        platform: kIsWeb ? 'web' : Platform.operatingSystem,
        sdkInt: 0,
        accessibilityConnected: false,
        supportsScreenshot: _captureBoundaryKey != null,
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getStatus');
      if (raw == null) return SkydiveNativeStatus.unsupported;
      return SkydiveNativeStatus(
        platform: (raw['platform'] as String?) ?? 'android',
        sdkInt: (raw['sdkInt'] as num?)?.toInt() ?? 0,
        accessibilityConnected: raw['accessibilityConnected'] as bool? ?? false,
        supportsScreenshot: raw['supportsScreenshot'] as bool? ?? false,
        componentName: (raw['componentName'] as String?) ?? '',
        packageName: (raw['packageName'] as String?) ?? '',
      );
    } catch (_) {
      return SkydiveNativeStatus.unsupported;
    }
  }

  Future<void> openAccessibilitySettings() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openAccessibilitySettings');
    } catch (_) {}
  }

  Future<void> openAppDetailsSettings() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openAppDetailsSettings');
    } catch (_) {}
  }

  Future<SkydiveCaptureResult> captureScreen({
    required bool includeSomBadges,
    int maxLongEdge = 1080,
    int jpegQuality = 72,
  }) async {
    if (_isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'captureScreen',
          <String, dynamic>{
            'includeSomBadges': includeSomBadges,
            'maxLongEdge': maxLongEdge,
            'jpegQuality': jpegQuality,
          },
        );
        if (raw != null && raw['error'] != 'accessibility_not_connected') {
          final elementsRaw = (raw['elements'] as List<dynamic>?) ?? const [];
          final elements = elementsRaw
              .whereType<Map<Object?, Object?>>()
              .map(SkydiveAxElement.fromMap)
              .toList(growable: false);
          final jpeg = raw['jpeg'] as Uint8List?;
          return SkydiveCaptureResult(
            ok: raw['ok'] as bool? ?? false,
            jpegBytes: jpeg,
            width: (raw['width'] as num?)?.toInt() ?? 0,
            height: (raw['height'] as num?)?.toInt() ?? 0,
            physWidth: (raw['physWidth'] as num?)?.toInt() ?? 1080,
            physHeight: (raw['physHeight'] as num?)?.toInt() ?? 2400,
            frontmostPackage: raw['frontmostPackage'] as String?,
            frontmostApp: raw['frontmostApp'] as String?,
            elements: elements,
            secureBlocked: raw['secureBlocked'] as bool? ?? false,
            error: raw['error'] as String?,
          );
        }
      } catch (_) {}
    }

    // Fallback: capture VoidChat's own RepaintBoundary (works on iOS & without Accessibility).
    return _captureFlutterBoundary(jpegQuality: jpegQuality);
  }

  Future<SkydiveCaptureResult> _captureFlutterBoundary({
    int jpegQuality = 72,
  }) async {
    final key = _captureBoundaryKey;
    final ctx = key?.currentContext;
    if (ctx == null) {
      return const SkydiveCaptureResult(
        ok: false,
        error: 'No screen capture surface available',
      );
    }
    try {
      final boundary =
          ctx.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        return const SkydiveCaptureResult(
          ok: false,
          error: 'RepaintBoundary unavailable',
        );
      }
      final image = await boundary.toImage(pixelRatio: 1.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final w = image.width;
      final h = image.height;
      image.dispose();
      if (byteData == null) {
        return const SkydiveCaptureResult(
          ok: false,
          error: 'Could not encode screen image',
        );
      }
      final decoded = img.decodePng(byteData.buffer.asUint8List());
      if (decoded == null) {
        return const SkydiveCaptureResult(
          ok: false,
          error: 'PNG decode failed',
        );
      }
      final jpeg = Uint8List.fromList(img.encodeJpg(decoded, quality: jpegQuality));
      return SkydiveCaptureResult(
        ok: true,
        jpegBytes: jpeg,
        width: w,
        height: h,
        physWidth: w,
        physHeight: h,
        frontmostPackage: 'com.auric.voidchat',
        frontmostApp: 'VoidChat',
      );
    } catch (err) {
      return SkydiveCaptureResult(ok: false, error: '$err');
    }
  }

  Future<SkydiveAxSnapshot> getAxSnapshot() async {
    if (!_isAndroid) return const SkydiveAxSnapshot();
    try {
      final raw =
          await _channel.invokeMapMethod<String, dynamic>('getAxSnapshot');
      if (raw == null) return const SkydiveAxSnapshot();
      final elementsRaw = (raw['elements'] as List<dynamic>?) ?? const [];
      final elements = elementsRaw
          .whereType<Map<Object?, Object?>>()
          .map(SkydiveAxElement.fromMap)
          .toList(growable: false);
      return SkydiveAxSnapshot(
        elements: elements,
        physWidth: (raw['physWidth'] as num?)?.toInt() ?? 1080,
        physHeight: (raw['physHeight'] as num?)?.toInt() ?? 2400,
        frameWidth: (raw['frameWidth'] as num?)?.toInt() ?? 0,
        frameHeight: (raw['frameHeight'] as num?)?.toInt() ?? 0,
        frontmostPackage: raw['frontmostPackage'] as String?,
        frontmostApp: raw['frontmostApp'] as String?,
      );
    } catch (_) {
      return const SkydiveAxSnapshot();
    }
  }

  Future<List<SkydiveAxElement>> getAxElements() async {
    final snapshot = await getAxSnapshot();
    return snapshot.elements;
  }

  Future<Map<String, dynamic>> executeNativeAction(
    Map<String, dynamic> args,
  ) async {
    if (!_isAndroid) {
      return const <String, dynamic>{
        'ok': false,
        'error': 'no_target_app',
        'detail': 'System-wide phone control requires Android Accessibility',
      };
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'executeAction',
        args,
      );
      return raw ?? const <String, dynamic>{'ok': false, 'error': 'null_result'};
    } catch (err) {
      return <String, dynamic>{'ok': false, 'error': '$err'};
    }
  }

  Future<void> setDrivingMode(bool driving) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setDrivingMode', {'driving': driving});
    } catch (_) {}
  }

  Future<void> showHud({
    required String status,
    required String detail,
    required bool active,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('showHud', {
        'status': status,
        'detail': detail,
        'active': active,
      });
    } catch (_) {}
  }

  Future<void> hideHud() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('hideHud');
    } catch (_) {}
  }

  Future<void> showConfirmOverlay({
    required String confirmId,
    required String summary,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('showConfirmOverlay', {
        'confirmId': confirmId,
        'summary': summary,
      });
    } catch (_) {}
  }

  Future<void> hideConfirmOverlay() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('hideConfirmOverlay');
    } catch (_) {}
  }

  Future<void> drawOverlayMark(Map<String, dynamic> mark) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('drawOverlayMark', mark);
    } catch (_) {}
  }

  Future<void> clearDrawings() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('clearDrawings');
    } catch (_) {}
  }

  Future<void> startForegroundKeepAlive({
    required String status,
    required String task,
    bool voiceActive = false,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('startForegroundKeepAlive', {
        'status': status,
        'task': task,
        'voiceActive': voiceActive,
      });
    } catch (_) {}
  }

  Future<void> stopForegroundKeepAlive() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopForegroundKeepAlive');
    } catch (_) {}
  }

  Future<void> playVoiceOutPcm16(Uint8List pcmBytes) async {
    if (!_isAndroid || pcmBytes.isEmpty) return;
    try {
      await _audioChannel.invokeMethod<void>('enqueuePcm16', {'bytes': pcmBytes});
    } catch (_) {}
  }

  Future<void> flushVoiceOut() async {
    if (!_isAndroid) return;
    try {
      await _audioChannel.invokeMethod<void>('flush');
    } catch (_) {}
  }

  Future<void> flushAudio() => flushVoiceOut();

  Future<void> setVoiceSessionActive(bool active) async {
    if (!_isAndroid) return;
    try {
      await _audioChannel.invokeMethod<void>('setVoiceSessionActive', {
        'active': active,
      });
    } catch (_) {}
  }

  Future<void> stopVoiceOut() async {
    if (!_isAndroid) return;
    try {
      await _audioChannel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  Future<void> dispose() async {
    await _nativeEventSub?.cancel();
    _nativeEventSub = null;
    await stopVoiceOut();
    await _eventController.close();
  }
}
