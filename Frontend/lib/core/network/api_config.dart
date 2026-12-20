import 'package:flutter/foundation.dart';

/// Environment-configurable API and WebSocket endpoints.
///
/// Override at build/run time with:
/// `flutter run --dart-define=API_URL=https://api.example.com`
abstract final class ApiConfig {
  static const String _definedApiUrl = String.fromEnvironment('API_URL');

  static String get baseUrl {
    if (_definedApiUrl.isNotEmpty) {
      return _stripTrailingSlash(_definedApiUrl);
    }
    if (kIsWeb) {
      return 'http://localhost:3000';
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'http://192.168.31.116:3000',
      _ => 'http://localhost:3000',
    };
  }

  static String get wsUrl {
    final uri = Uri.parse(baseUrl);
    final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
    final wsUri = uri.replace(scheme: wsScheme, path: '/ws');
    return wsUri.toString();
  }

  static String mediaUrl(String mediaId) => '$baseUrl/api/media/$mediaId';

  static String _stripTrailingSlash(String value) {
    var result = value.trim();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}
