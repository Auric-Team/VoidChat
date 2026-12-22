import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../crypto/e2ee_service.dart';
import 'api_config.dart';

/// Persists and rotates JWT access/refresh tokens via [KeyVault].
class TokenStore {
  TokenStore(this._vault);

  static const String _accessTokenKey = 'voidchat.auth.access_token';
  static const String _refreshTokenKey = 'voidchat.auth.refresh_token';

  final KeyVault _vault;

  Future<String?> getAccessToken() => _vault.read(_accessTokenKey);
  Future<String?> getRefreshToken() => _vault.read(_refreshTokenKey);

  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    await _vault.write(_accessTokenKey, accessToken);
    await _vault.write(_refreshTokenKey, refreshToken);
  }

  Future<void> clearTokens() async {
    await _vault.delete(_accessTokenKey);
    await _vault.delete(_refreshTokenKey);
  }
}

/// Dio HTTP client with bearer injection and serialized refresh-token rotation.
class ApiClient {
  ApiClient({
    required this.tokenStore,
    String? baseUrl,
    this.onSessionExpired,
    this.onTokenRefreshed,
    Dio? dioOverride,
  })  : _baseUrl = baseUrl ?? ApiConfig.baseUrl,
        _dio = dioOverride ??
            Dio(
              BaseOptions(
                baseUrl: baseUrl ?? ApiConfig.baseUrl,
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 20),
                sendTimeout: const Duration(seconds: 30),
                headers: const <String, String>{
                  'Content-Type': 'application/json',
                  'Accept': 'application/json',
                },
              ),
            ),
        _refreshDio = Dio(
          BaseOptions(
            baseUrl: baseUrl ?? ApiConfig.baseUrl,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
            headers: const <String, String>{
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
          ),
        ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: _onRequest,
        onError: _onError,
      ),
    );
  }

  final TokenStore tokenStore;
  final String _baseUrl;
  final Dio _dio;
  final Dio _refreshDio;
  final void Function()? onSessionExpired;
  final void Function()? onTokenRefreshed;

  Completer<bool>? _refreshCompleter;

  Dio get raw => _dio;

  static const Set<String> _publicAuthPaths = <String>{
    '/api/auth/login',
    '/api/auth/register',
    '/api/auth/refresh',
    '/api/auth/recover',
  };

  Future<void> _onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final isPublic = _publicAuthPaths.any(options.path.startsWith);
    if (!isPublic) {
      final token = await tokenStore.getAccessToken();
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    }
    handler.next(options);
  }

  Future<void> _onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final status = err.response?.statusCode;
    final path = err.requestOptions.path;
    final alreadyRetried = err.requestOptions.extra['_retried'] == true;
    final isPublic = _publicAuthPaths.any(path.startsWith);

    if (status == 401 && !alreadyRetried && !isPublic) {
      final refreshed = await _refreshSession();
      if (refreshed) {
        final nextToken = await tokenStore.getAccessToken();
        final options = err.requestOptions;
        options.extra['_retried'] = true;
        if (nextToken != null && nextToken.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $nextToken';
        }
        try {
          final response = await _dio.fetch<dynamic>(options);
          handler.resolve(response);
          return;
        } on DioException catch (retryErr) {
          handler.next(retryErr);
          return;
        }
      }
    }

    handler.next(err);
  }

  /// Ensures concurrent 401 responses share a single refresh-token rotation
  /// so the server never interprets parallel requests as token reuse.
  Future<bool> _refreshSession() async {
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }
    final completer = Completer<bool>();
    _refreshCompleter = completer;

    try {
      final refreshToken = await tokenStore.getRefreshToken();
      if (refreshToken == null || refreshToken.isEmpty) {
        await tokenStore.clearTokens();
        onSessionExpired?.call();
        completer.complete(false);
        return false;
      }

      final response = await _refreshDio.post<Map<String, dynamic>>(
        '/api/auth/refresh',
        data: <String, dynamic>{'refreshToken': refreshToken},
      );

      final data = response.data;
      final newAccess = data?['accessToken'] as String?;
      final newRefresh = data?['refreshToken'] as String?;

      if (newAccess == null || newRefresh == null) {
        await tokenStore.clearTokens();
        onSessionExpired?.call();
        completer.complete(false);
        return false;
      }

      await tokenStore.saveTokens(
        accessToken: newAccess,
        refreshToken: newRefresh,
      );
      onTokenRefreshed?.call();
      completer.complete(true);
      return true;
    } on DioException catch (err) {
      final status = err.response?.statusCode;
      // Only revoke local session when the server explicitly rejects the token.
      // Transient offline / timeout / 5xx errors must preserve the session.
      if (status == 401 || status == 403) {
        await tokenStore.clearTokens();
        onSessionExpired?.call();
      }
      completer.complete(false);
      return false;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      _refreshCompleter = null;
    }
  }

  /// Proactively refreshes the access token (e.g. before WS reconnect).
  Future<bool> refreshTokensNow() => _refreshSession();

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    return _dio.get<T>(
      path,
      queryParameters: queryParameters,
      options: options,
    );
  }

  Future<Response<T>> post<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    return _dio.post<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
    );
  }

  Future<Response<T>> put<T>(
    String path, {
    Object? data,
    Options? options,
  }) {
    return _dio.put<T>(path, data: data, options: options);
  }

  Future<Response<T>> patch<T>(
    String path, {
    Object? data,
    Options? options,
  }) {
    return _dio.patch<T>(path, data: data, options: options);
  }

  Future<Response<T>> delete<T>(
    String path, {
    Object? data,
    Options? options,
  }) {
    return _dio.delete<T>(path, data: data, options: options);
  }

  /// Uploads raw or E2EE-encrypted media bytes to `/api/media/upload`.
  Future<Map<String, dynamic>> uploadMediaBytes({
    required Uint8List bytes,
    required String filename,
    required String mimeType,
    bool isEncrypted = true,
    int? width,
    int? height,
    int? durationMs,
  }) async {
    final fields = <String, dynamic>{
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: DioMediaType.parse(mimeType),
      ),
      'isEncrypted': isEncrypted.toString(),
      if (width != null) 'width': width.toString(),
      if (height != null) 'height': height.toString(),
      if (durationMs != null) 'durationMs': durationMs.toString(),
    };

    final formData = FormData.fromMap(fields);
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/media/upload',
      data: formData,
      options: Options(
        contentType: 'multipart/form-data',
        sendTimeout: const Duration(minutes: 5),
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    return response.data ?? <String, dynamic>{};
  }

  /// Downloads media bytes with bearer auth header.
  Future<Uint8List> downloadMediaBytes(String mediaId) async {
    final response = await _dio.get<List<int>>(
      '/api/media/$mediaId',
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    return Uint8List.fromList(response.data ?? const <int>[]);
  }

  /// Extracts a human-readable error message from a [DioException].
  static String extractErrorMessage(
    Object error, {
    String fallback = 'Something went wrong. Please try again.',
  }) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['error'] is String) {
        return data['error'] as String;
      }
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return 'Connection timed out.';
      }
      if (error.type == DioExceptionType.connectionError) {
        return 'Cannot reach server.';
      }
    }
    return fallback;
  }

  String get baseUrl => _baseUrl;
}
