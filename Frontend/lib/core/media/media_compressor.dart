import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image/image.dart' as img;

/// Result of aggressive client-side image compression.
class CompressedImageResult {
  const CompressedImageResult({
    required this.bytes,
    required this.width,
    required this.height,
    required this.mimeType,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final String mimeType;
}

/// Aggressive WhatsApp-speed media compression before E2EE wrapping/upload.
class MediaCompressor {
  const MediaCompressor({
    this.maxDimension = 1280,
    this.quality = 72,
  });

  final int maxDimension;
  final int quality;

  /// Compresses an image file path to WebP (fallback JPEG) capped at
  /// [maxDimension]px on the longest edge with quality [quality].
  Future<CompressedImageResult> compressImageFile(
    String filePath, {
    bool preferWebp = true,
  }) async {
    final format = preferWebp ? CompressFormat.webp : CompressFormat.jpeg;
    final mime = preferWebp ? 'image/webp' : 'image/jpeg';

    Uint8List? compressed = await FlutterImageCompress.compressWithFile(
      filePath,
      minWidth: maxDimension,
      minHeight: maxDimension,
      quality: quality,
      format: format,
      keepExif: false,
    );

    if (compressed == null || compressed.isEmpty) {
      compressed = await FlutterImageCompress.compressWithFile(
        filePath,
        minWidth: maxDimension,
        minHeight: maxDimension,
        quality: quality,
        format: CompressFormat.jpeg,
        keepExif: false,
      );
      if (compressed == null || compressed.isEmpty) {
        throw StateError('Failed to compress image at $filePath.');
      }
      final dims = await _decodeDimensions(compressed);
      return CompressedImageResult(
        bytes: compressed,
        width: dims.$1,
        height: dims.$2,
        mimeType: 'image/jpeg',
      );
    }

    final dims = await _decodeDimensions(compressed);
    return CompressedImageResult(
      bytes: compressed,
      width: dims.$1,
      height: dims.$2,
      mimeType: mime,
    );
  }

  /// Compresses profile/group avatars at crisp 1024x1024 max, Q92 so enlarged
  /// avatars remain razor sharp on Retina 3x call screens.
  Future<CompressedImageResult> compressAvatarFile(
    File file, {
    bool preferWebp = false,
  }) async {
    const avatarMax = 1024;
    const avatarQuality = 92;
    final format = preferWebp ? CompressFormat.webp : CompressFormat.jpeg;
    final mime = preferWebp ? 'image/webp' : 'image/jpeg';

    Uint8List? compressed = await FlutterImageCompress.compressWithFile(
      file.path,
      minWidth: avatarMax,
      minHeight: avatarMax,
      quality: avatarQuality,
      format: format,
      keepExif: false,
    );

    if (compressed == null || compressed.isEmpty) {
      compressed = await FlutterImageCompress.compressWithFile(
        file.path,
        minWidth: avatarMax,
        minHeight: avatarMax,
        quality: avatarQuality,
        format: CompressFormat.jpeg,
        keepExif: false,
      );
      if (compressed == null || compressed.isEmpty) {
        final raw = await file.readAsBytes();
        final dims = await _decodeDimensions(raw);
        return CompressedImageResult(
          bytes: raw,
          width: dims.$1,
          height: dims.$2,
          mimeType: 'image/jpeg',
        );
      }
      final dims = await _decodeDimensions(compressed);
      return CompressedImageResult(
        bytes: compressed,
        width: dims.$1,
        height: dims.$2,
        mimeType: 'image/jpeg',
      );
    }

    final dims = await _decodeDimensions(compressed);
    return CompressedImageResult(
      bytes: compressed,
      width: dims.$1,
      height: dims.$2,
      mimeType: mime,
    );
  }

  /// Compresses raw image bytes to WebP/JPEG capped at [maxDimension]px.
  Future<CompressedImageResult> compressImageBytes(
    Uint8List sourceBytes, {
    bool preferWebp = true,
  }) async {
    final format = preferWebp ? CompressFormat.webp : CompressFormat.jpeg;
    final mime = preferWebp ? 'image/webp' : 'image/jpeg';

    final compressed = await FlutterImageCompress.compressWithList(
      sourceBytes,
      minWidth: maxDimension,
      minHeight: maxDimension,
      quality: quality,
      format: format,
      keepExif: false,
    );

    final dims = await _decodeDimensions(compressed);
    return CompressedImageResult(
      bytes: compressed,
      width: dims.$1,
      height: dims.$2,
      mimeType: mime,
    );
  }

  Future<(int, int)> _decodeDimensions(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = (frame.image.width, frame.image.height);
      frame.image.dispose();
      codec.dispose();
      return size;
    } catch (_) {
      return (0, 0);
    }
  }

  /// Bakes a row-major 4x5 RGBA ColorFilter matrix (20 elements) into [imageBytes]
  /// on a background isolate and encodes the result as JPEG.
  static Future<Uint8List> applyColorMatrixToImage(
    Uint8List imageBytes,
    List<double> matrix20, {
    int quality = 88,
  }) {
    if (matrix20.length != 20) {
      return Future<Uint8List>.value(imageBytes);
    }
    final matrixCopy = List<double>.from(matrix20, growable: false);
    return Isolate.run<Uint8List>(() {
      final decoded = img.decodeImage(imageBytes);
      if (decoded == null) return imageBytes;

      final m0 = matrixCopy[0], m1 = matrixCopy[1], m2 = matrixCopy[2], m3 = matrixCopy[3], m4 = matrixCopy[4];
      final m5 = matrixCopy[5], m6 = matrixCopy[6], m7 = matrixCopy[7], m8 = matrixCopy[8], m9 = matrixCopy[9];
      final m10 = matrixCopy[10], m11 = matrixCopy[11], m12 = matrixCopy[12], m13 = matrixCopy[13], m14 = matrixCopy[14];
      final m15 = matrixCopy[15], m16 = matrixCopy[16], m17 = matrixCopy[17], m18 = matrixCopy[18], m19 = matrixCopy[19];

      for (final pixel in decoded) {
        final r = pixel.r.toDouble();
        final g = pixel.g.toDouble();
        final b = pixel.b.toDouble();
        final a = pixel.a.toDouble();

        final nr = (m0 * r + m1 * g + m2 * b + m3 * a + m4).clamp(0.0, 255.0);
        final ng = (m5 * r + m6 * g + m7 * b + m8 * a + m9).clamp(0.0, 255.0);
        final nb = (m10 * r + m11 * g + m12 * b + m13 * a + m14).clamp(0.0, 255.0);
        final na = (m15 * r + m16 * g + m17 * b + m18 * a + m19).clamp(0.0, 255.0);

        pixel
          ..r = nr
          ..g = ng
          ..b = nb
          ..a = na;
      }

      return Uint8List.fromList(img.encodeJpg(decoded, quality: quality));
    });
  }
}
