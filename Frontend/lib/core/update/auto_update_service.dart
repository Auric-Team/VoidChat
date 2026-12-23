import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart' hide Sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/e2ee_service.dart';
import '../network/api_config.dart';

typedef ApkInstallerCallback = Future<bool> Function(String apkPath);
typedef StorageDirProvider = Future<Directory> Function();

class _UpdateState {
  const _UpdateState({
    this.appliedVersionId,
    this.downloadingVersionId,
    this.stagedVersionId,
    this.stagedApkPath,
    this.stagedApkSha256,
  });

  final String? appliedVersionId;
  final String? downloadingVersionId;
  final String? stagedVersionId;
  final String? stagedApkPath;
  final String? stagedApkSha256;

  _UpdateState copyWith({
    String? appliedVersionId,
    String? downloadingVersionId,
    String? stagedVersionId,
    String? stagedApkPath,
    String? stagedApkSha256,
    bool clearDownloading = false,
    bool clearStaged = false,
  }) {
    return _UpdateState(
      appliedVersionId: appliedVersionId ?? this.appliedVersionId,
      downloadingVersionId: clearDownloading
          ? null
          : (downloadingVersionId ?? this.downloadingVersionId),
      stagedVersionId:
          clearStaged ? null : (stagedVersionId ?? this.stagedVersionId),
      stagedApkPath: clearStaged ? null : (stagedApkPath ?? this.stagedApkPath),
      stagedApkSha256:
          clearStaged ? null : (stagedApkSha256 ?? this.stagedApkSha256),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'appliedVersionId': appliedVersionId,
        'downloadingVersionId': downloadingVersionId,
        'stagedVersionId': stagedVersionId,
        'stagedApkPath': stagedApkPath,
        'stagedApkSha256': stagedApkSha256,
      };

  static _UpdateState fromJson(Map<String, dynamic> json) {
    return _UpdateState(
      appliedVersionId: json['appliedVersionId'] as String?,
      downloadingVersionId: json['downloadingVersionId'] as String?,
      stagedVersionId: json['stagedVersionId'] as String?,
      stagedApkPath: json['stagedApkPath'] as String?,
      stagedApkSha256: json['stagedApkSha256'] as String?,
    );
  }
}

class _LatestUpdateInfo {
  const _LatestUpdateInfo({
    required this.versionId,
    required this.zipSizeBytes,
    required this.zipSha256,
    required this.apkSha256,
    required this.downloadUrl,
  });

  final String versionId;
  final int zipSizeBytes;
  final String zipSha256;
  final String apkSha256;
  final String downloadUrl;

  static _LatestUpdateInfo? tryParse(Map<String, dynamic> json) {
    if (json['available'] != true) return null;
    final versionId = json['versionId'];
    final zipSizeBytes = json['zipSizeBytes'];
    final zipSha256 = json['zipSha256'];
    final apkSha256 = json['apkSha256'];
    final downloadUrl = json['downloadUrl'];
    if (versionId is! String ||
        zipSizeBytes is! num ||
        zipSha256 is! String ||
        apkSha256 is! String ||
        downloadUrl is! String) {
      return null;
    }
    return _LatestUpdateInfo(
      versionId: versionId,
      zipSizeBytes: zipSizeBytes.toInt(),
      zipSha256: zipSha256.toLowerCase(),
      apkSha256: apkSha256.toLowerCase(),
      downloadUrl: downloadUrl,
    );
  }
}

/// Silent, resumable background APK updater.
///
/// Downloads zipped APKs over HTTP `Range` requests, pauses cleanly on app
/// backgrounding while preserving the exact `.zip.part` byte offset, extracts
/// in a background isolate once verified, and triggers the native installer on
/// the next app launch. All errors are swallowed silently.
class AutoUpdateService {
  AutoUpdateService({
    String? baseUrl,
    StorageDirProvider? storageDirProvider,
    KeyVault? keyVault,
    ApkInstallerCallback? apkInstaller,
  })  : _baseUrl = _trimTrailingSlash(baseUrl ?? ApiConfig.baseUrl),
        _storageDirProvider =
            storageDirProvider ?? getApplicationSupportDirectory,
        _keyVault = keyVault,
        _apkInstaller = apkInstaller ?? _defaultAndroidInstaller;

  static const MethodChannel _channel = MethodChannel('voidchat/updater');
  static const String _vaultStateKey = 'voidchat.updater.state';
  static const int _flushIntervalBytes = 64 * 1024;

  final String _baseUrl;
  final StorageDirProvider _storageDirProvider;
  final KeyVault? _keyVault;
  final ApkInstallerCallback _apkInstaller;

  HttpClient? _activeClient;
  bool _pauseRequested = false;
  bool _isDownloading = false;
  Future<void>? _activeDownloadFuture;

  static Future<bool> _defaultAndroidInstaller(String apkPath) async {
    if (!Platform.isAndroid) return false;
    final result = await _channel.invokeMethod<bool>(
      'installApk',
      <String, dynamic>{'path': apkPath},
    );
    return result ?? false;
  }

  static Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    try {
      final result =
          await _channel.invokeMethod<bool>('canRequestPackageInstalls');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Returns the currently installed Android `versionCode`, or `null` on other
  /// platforms / test environments.
  static Future<int?> getInstalledVersionCode() async {
    if (!Platform.isAndroid) return null;
    try {
      final result =
          await _channel.invokeMethod<num>('getInstalledVersionCode');
      return result?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Invoked at app launch: installs any verified staged APK first, then
  /// silently checks and downloads a newer build in the background.
  Future<void> onAppStart() async {
    try {
      final dir = await _ensureUpdatesDir();
      final state = await _loadState(dir);

      if (state.stagedVersionId != null &&
          state.stagedVersionId != state.appliedVersionId &&
          state.stagedApkPath != null &&
          state.stagedApkSha256 != null) {
        final stagedFile = File(state.stagedApkPath!);
        if (stagedFile.existsSync()) {
          final actualHash = await _sha256File(stagedFile);
          if (actualHash == state.stagedApkSha256!.toLowerCase()) {
            final installed = await _apkInstaller(stagedFile.path);
            if (installed) {
              await _saveState(
                dir,
                state.copyWith(
                  appliedVersionId: state.stagedVersionId,
                  clearStaged: true,
                ),
              );
              await _cleanupStaleApkFiles(dir, keepPath: stagedFile.path);
            }
          } else {
            await _safeDelete(stagedFile);
            await _saveState(dir, state.copyWith(clearStaged: true));
          }
        } else {
          await _saveState(dir, state.copyWith(clearStaged: true));
        }
      }
    } catch (e) {
      _log('onAppStart staged check failed: $e');
    }

    unawaited(checkAndDownload());
  }

  /// Checks `/api/updates/latest` and downloads the zipped APK with exact-byte
  /// HTTP `Range` resume support. Safe to await or fire-and-forget.
  Future<void> checkAndDownload() {
    if (_isDownloading && _activeDownloadFuture != null) {
      return _activeDownloadFuture!;
    }
    _pauseRequested = false;
    _isDownloading = true;
    final future = _runCheckAndDownload().whenComplete(() {
      _isDownloading = false;
      _activeDownloadFuture = null;
    });
    _activeDownloadFuture = future;
    return future;
  }

  /// Aborts the active HTTP stream immediately and waits for `.zip.part` to
  /// flush and close cleanly, preserving the exact byte offset on disk.
  Future<void> pause() async {
    _pauseRequested = true;
    try {
      _activeClient?.close(force: true);
    } catch (_) {
      // Ignore socket close races.
    }
    final active = _activeDownloadFuture;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        // Silent updater never throws out of pause().
      }
    }
  }

  /// Resumes a paused download from the exact byte offset recorded on disk.
  Future<void> resume() {
    _pauseRequested = false;
    return checkAndDownload();
  }

  Future<void> _runCheckAndDownload() async {
    try {
      final dir = await _ensureUpdatesDir();
      var state = await _loadState(dir);

      final latest = await _fetchLatest();
      if (latest == null || _pauseRequested) return;

      if (latest.versionId == state.appliedVersionId ||
          latest.versionId == state.stagedVersionId) {
        return;
      }

      final partFile = File(p.join(dir.path, '${latest.versionId}.zip.part'));
      if (state.downloadingVersionId != latest.versionId) {
        await _cleanupPartFiles(dir, keepPath: partFile.path);
        if (partFile.existsSync()) {
          await _safeDelete(partFile);
        }
        state = state.copyWith(downloadingVersionId: latest.versionId);
        await _saveState(dir, state);
      }

      var existingBytes = partFile.existsSync() ? partFile.lengthSync() : 0;
      if (existingBytes > latest.zipSizeBytes) {
        await _safeDelete(partFile);
        existingBytes = 0;
      }

      if (existingBytes < latest.zipSizeBytes) {
        final completed = await _downloadWithRange(
          latest: latest,
          partFile: partFile,
          startOffset: existingBytes,
        );
        if (!completed || _pauseRequested) return;
      }

      if (!partFile.existsSync() ||
          partFile.lengthSync() != latest.zipSizeBytes) {
        return;
      }

      final zipHash = await _sha256File(partFile);
      if (zipHash != latest.zipSha256) {
        _log('zip sha256 mismatch for ${latest.versionId}, resetting part');
        await _safeDelete(partFile);
        return;
      }

      final stagedApkPath = p.join(dir.path, 'staged_${latest.versionId}.apk');
      final extracted = await _extractApkInIsolate(
        partFile.path,
        stagedApkPath,
      );
      if (!extracted) {
        await _safeDelete(File(stagedApkPath));
        await _safeDelete(partFile);
        return;
      }

      final stagedApkFile = File(stagedApkPath);
      final apkHash = await _sha256File(stagedApkFile);
      if (apkHash != latest.apkSha256) {
        _log('apk sha256 mismatch for ${latest.versionId}, discarding');
        await _safeDelete(stagedApkFile);
        await _safeDelete(partFile);
        return;
      }

      await _safeDelete(partFile);
      await _cleanupStaleApkFiles(dir, keepPath: stagedApkPath);
      await _saveState(
        dir,
        state.copyWith(
          stagedVersionId: latest.versionId,
          stagedApkPath: stagedApkPath,
          stagedApkSha256: apkHash,
          clearDownloading: true,
        ),
      );
    } catch (e) {
      _log('checkAndDownload failed silently: $e');
    }
  }

  Future<_LatestUpdateInfo?> _fetchLatest() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('$_baseUrl/api/updates/latest');
      final request = await client.getUrl(uri);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) return null;
      final body = await utf8.decodeStream(response);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      return _LatestUpdateInfo.tryParse(decoded);
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _downloadWithRange({
    required _LatestUpdateInfo latest,
    required File partFile,
    required int startOffset,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    _activeClient = client;
    RandomAccessFile? raf;

    try {
      final downloadUri = _resolveDownloadUri(latest.downloadUrl);
      final request = await client.getUrl(downloadUri);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$startOffset-');

      final response = await request.close();
      if (_pauseRequested) return false;

      if (response.statusCode == HttpStatus.partialContent) {
        raf = await partFile.open(mode: FileMode.append);
      } else if (response.statusCode == HttpStatus.ok) {
        // Server ignored Range header; restart cleanly from byte 0.
        if (partFile.existsSync()) {
          await _safeDelete(partFile);
        }
        raf = await partFile.open(mode: FileMode.write);
      } else if (response.statusCode ==
          HttpStatus.requestedRangeNotSatisfiable) {
        if (partFile.existsSync() &&
            partFile.lengthSync() == latest.zipSizeBytes) {
          return true;
        }
        await _safeDelete(partFile);
        return false;
      } else {
        return false;
      }

      var bytesSinceFlush = 0;

      await for (final chunk in response) {
        if (_pauseRequested) {
          await raf.flush();
          return false;
        }
        await raf.writeFrom(chunk);
        bytesSinceFlush += chunk.length;
        if (bytesSinceFlush >= _flushIntervalBytes) {
          await raf.flush();
          bytesSinceFlush = 0;
        }
      }

      await raf.flush();
      return !_pauseRequested;
    } catch (e) {
      if (!_pauseRequested) {
        _log('range download interrupted: $e');
      }
      return false;
    } finally {
      if (raf != null) {
        try {
          await raf.flush();
          await raf.close();
        } catch (_) {
          // Ignore close errors after forced abort.
        }
      }
      _activeClient = null;
      client.close(force: true);
    }
  }

  Uri _resolveDownloadUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return Uri.parse(trimmed);
    }
    if (trimmed.startsWith('/')) {
      return Uri.parse('$_baseUrl$trimmed');
    }
    return Uri.parse('$_baseUrl/$trimmed');
  }

  Future<Directory> _ensureUpdatesDir() async {
    final root = await _storageDirProvider();
    final updatesDir = Directory(p.join(root.path, 'updates'));
    if (!updatesDir.existsSync()) {
      await updatesDir.create(recursive: true);
    }
    return updatesDir;
  }

  File _stateFile(Directory updatesDir) =>
      File(p.join(updatesDir.path, 'state.json'));

  Future<_UpdateState> _loadState(Directory updatesDir) async {
    try {
      final file = _stateFile(updatesDir);
      if (file.existsSync()) {
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return _UpdateState.fromJson(decoded);
        }
      }
      final vaultRaw = await _keyVault?.read(_vaultStateKey);
      if (vaultRaw != null && vaultRaw.isNotEmpty) {
        final decoded = jsonDecode(vaultRaw);
        if (decoded is Map<String, dynamic>) {
          return _UpdateState.fromJson(decoded);
        }
      }
    } catch (_) {
      // Corrupt state falls back cleanly.
    }
    return const _UpdateState();
  }

  Future<void> _saveState(Directory updatesDir, _UpdateState state) async {
    final encoded = jsonEncode(state.toJson());
    try {
      final file = _stateFile(updatesDir);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(encoded, flush: true);
      if (file.existsSync()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    } catch (e) {
      _log('saveState file failed: $e');
    }
    try {
      await _keyVault?.write(_vaultStateKey, encoded);
    } catch (_) {
      // KeyVault persistence is best-effort mirror.
    }
  }

  Future<void> _cleanupPartFiles(Directory dir, {String? keepPath}) async {
    try {
      await for (final entity in dir.list()) {
        if (entity is File &&
            entity.path.endsWith('.zip.part') &&
            entity.path != keepPath) {
          await _safeDelete(entity);
        }
      }
    } catch (_) {}
  }

  Future<void> _cleanupStaleApkFiles(Directory dir, {String? keepPath}) async {
    try {
      await for (final entity in dir.list()) {
        if (entity is File &&
            entity.path.endsWith('.apk') &&
            entity.path != keepPath) {
          await _safeDelete(entity);
        }
      }
    } catch (_) {}
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static Future<String> _sha256File(File file) async {
    final sha256 = Sha256();
    final sink = sha256.newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final digest = await sink.hash();
    return digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static Future<bool> _extractApkInIsolate(
    String zipPath,
    String outputApkPath,
  ) {
    return Isolate.run<bool>(() {
      final zipBytes = File(zipPath).readAsBytesSync();
      final archive = ZipDecoder().decodeBytes(zipBytes);
      ArchiveFile? apkEntry;
      for (final entry in archive.files) {
        if (entry.isFile && entry.name.toLowerCase().endsWith('.apk')) {
          apkEntry = entry;
          break;
        }
      }
      if (apkEntry == null) return false;

      final outFile = File(outputApkPath);
      outFile.parent.createSync(recursive: true);
      final bytes = apkEntry.readBytes();
      if (bytes == null || bytes.isEmpty) return false;
      outFile.writeAsBytesSync(bytes, flush: true);
      return true;
    });
  }

  static String _trimTrailingSlash(String input) {
    var out = input.trim();
    while (out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  static void _log(String message) {
    if (kDebugMode) {
      debugPrint('[AutoUpdate] $message');
    }
  }
}
