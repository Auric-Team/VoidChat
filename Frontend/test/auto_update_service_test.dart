import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' hide Sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/update/auto_update_service.dart';

Future<String> _sha256Hex(List<int> bytes) async {
  final digest = await Sha256().hash(bytes);
  return digest.bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

void main() {
  test('AutoUpdateService pauses mid-stream, resumes at exact Range offset, verifies SHA-256, extracts APK, and installs once on next launch', () async {
    final tempDir = await Directory.systemTemp.createTemp('voidchat_upd_test_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    // Build an incompressible random fake APK (> 256 KB even after deflate)
    // so mid-stream pause cleanly splits the transfer across multiple chunks.
    final rng = Random(42);
    final apkBytes = Uint8List.fromList(
      List<int>.generate(262144, (_) => rng.nextInt(256)),
    );
    final apkSha = await _sha256Hex(apkBytes);

    final archive = Archive()
      ..addFile(ArchiveFile('voidchat-release.apk', apkBytes.length, apkBytes));
    final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive));
    final zipSha = await _sha256Hex(zipBytes);
    final versionId = '1797800000000-${apkSha.substring(0, 12)}';

    final recordedRanges = <String?>[];
    final firstChunkSent = Completer<void>();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      if (request.uri.path == '/api/updates/latest') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, dynamic>{
            'available': true,
            'versionId': versionId,
            'fileName': 'voidchat-release.apk',
            'uploadedAtMs': 1797800000000,
            'apkSizeBytes': apkBytes.length,
            'apkSha256': apkSha,
            'zipSizeBytes': zipBytes.length,
            'zipSha256': zipSha,
            'downloadUrl': '/api/updates/download/$versionId',
          }),
        );
        await request.response.close();
        return;
      }

      if (request.uri.path == '/api/updates/download/$versionId') {
        final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
        recordedRanges.add(rangeHeader);

        var start = 0;
        var end = zipBytes.length - 1;
        var statusCode = HttpStatus.ok;
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final spec = rangeHeader.substring(6).split('-');
          start = int.parse(spec[0]);
          if (spec.length > 1 && spec[1].isNotEmpty) {
            end = int.parse(spec[1]);
          }
          statusCode = HttpStatus.partialContent;
        }

        final slice = zipBytes.sublist(start, end + 1);
        request.response.bufferOutput = false;
        request.response.statusCode = statusCode;
        request.response.headers.set('Accept-Ranges', 'bytes');
        request.response.headers.contentType =
            ContentType('application', 'zip');
        request.response.contentLength = slice.length;
        if (statusCode == HttpStatus.partialContent) {
          request.response.headers.set(
            'Content-Range',
            'bytes $start-$end/${zipBytes.length}',
          );
        }

        // Stream in small chunks so pause() interrupts cleanly mid-transfer.
        const chunkSize = 8192;
        try {
          for (var offset = 0; offset < slice.length; offset += chunkSize) {
            final chunkEnd = (offset + chunkSize <= slice.length)
                ? offset + chunkSize
                : slice.length;
            request.response.add(slice.sublist(offset, chunkEnd));
            await request.response.flush();
            if (!firstChunkSent.isCompleted) {
              firstChunkSent.complete();
            }
            if (recordedRanges.length == 1) {
              // Slow down only the first request so pause() interrupts mid-stream.
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
          }
          await request.response.close();
        } catch (_) {
          // Client aborted connection on pause() — expected.
        }
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${server.port}';
    final vault = InMemoryKeyVault();
    final installedPaths = <String>[];

    final updater1 = AutoUpdateService(
      baseUrl: baseUrl,
      storageDirProvider: () async => tempDir,
      keyVault: vault,
      apkInstaller: (apkPath) async {
        installedPaths.add(apkPath);
        return true;
      },
    );

    // 1. Start download, wait until real partial bytes are written on disk, then pause().
    final downloadFuture = updater1.checkAndDownload();
    await firstChunkSent.future;
    final updatesDir = Directory(p.join(tempDir.path, 'updates'));
    File? partFile;
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (updatesDir.existsSync()) {
        final found = updatesDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.zip.part'))
            .toList();
        if (found.isNotEmpty && found.first.lengthSync() > 0) {
          partFile = found.first;
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(partFile, isNotNull);
    await updater1.pause();
    await downloadFuture;

    final partialLen = await partFile!.length();
    expect(partialLen, greaterThan(0));
    expect(partialLen, lessThan(zipBytes.length));

    // 2. Resume download and verify exact Range continuation + extraction.
    await updater1.resume();

    expect(recordedRanges.length, greaterThanOrEqualTo(2));
    expect(recordedRanges[1], equals('bytes=$partialLen-'));

    // Part file must be deleted after successful verify + extract.
    expect(await partFile.exists(), isFalse);
    final stagedApk = File(p.join(updatesDir.path, 'staged_$versionId.apk'));
    expect(await stagedApk.exists(), isTrue);
    expect(await stagedApk.readAsBytes(), equals(apkBytes));
    expect(installedPaths, isEmpty);

    // 3. Simulate next launch -> triggers installer ONCE, then stays applied.
    final updater2 = AutoUpdateService(
      baseUrl: baseUrl,
      storageDirProvider: () async => tempDir,
      keyVault: vault,
      apkInstaller: (apkPath) async {
        installedPaths.add(apkPath);
        return true;
      },
    );
    await updater2.onAppStart();
    await updater2.pause();
    expect(installedPaths, equals(<String>[stagedApk.path]));

    // Subsequent launch must NOT re-install the already applied versionId.
    final updater3 = AutoUpdateService(
      baseUrl: baseUrl,
      storageDirProvider: () async => tempDir,
      keyVault: vault,
      apkInstaller: (apkPath) async {
        installedPaths.add(apkPath);
        return true;
      },
    );
    await updater3.onAppStart();
    await updater3.pause();
    expect(installedPaths.length, equals(1));
  });
}
