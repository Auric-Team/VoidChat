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
    return 'http://82.41.67.10:1111';
  }

  static String get wsUrl {
    final uri = Uri.parse(baseUrl);
    final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
    final wsUri = uri.replace(scheme: wsScheme, path: '/ws');
    return wsUri.toString();
  }

  static String get skydiveWsUrl {
    final uri = Uri.parse(baseUrl);
    final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
    final wsUri = uri.replace(scheme: wsScheme, path: '/ws/skydive');
    return wsUri.toString();
  }

  static String mediaUrl(String mediaId) => '$baseUrl/api/media/$mediaId';

  static String resolveUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('/')) {
      return '$baseUrl$trimmed';
    }
    return '$baseUrl/$trimmed';
  }

  static String _stripTrailingSlash(String value) {
    var result = value.trim();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}
