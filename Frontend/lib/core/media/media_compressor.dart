import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';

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
}
