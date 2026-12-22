import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_typography.dart';
import '../../../core/db/app_database.dart';
import '../chat_models.dart';
import '../chat_repository.dart';

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Decrypted JSON payload helper for `file`, `video`, `location`, and `gif` messages.
@immutable
class RichPayloadMeta {
  const RichPayloadMeta({
    this.mediaKey,
    this.mediaNonce,
    this.mimeType,
    this.fileName,
    this.sizeBytes,
    this.durationMs,
    this.caption,
    this.lat,
    this.lng,
    this.label,
    this.gifUrl,
    this.gifPreviewUrl,
    this.gifTitle,
    this.width,
    this.height,
  });

  final String? mediaKey;
  final String? mediaNonce;
  final String? mimeType;
  final String? fileName;
  final int? sizeBytes;
  final int? durationMs;
  final String? caption;
  final double? lat;
  final double? lng;
  final String? label;
  final String? gifUrl;
  final String? gifPreviewUrl;
  final String? gifTitle;
  final int? width;
  final int? height;

  String toJsonString() => jsonEncode(<String, dynamic>{
        'v': 1,
        if (mediaKey != null) 'mediaKey': mediaKey,
        if (mediaNonce != null) 'mediaNonce': mediaNonce,
        if (mimeType != null) 'mimeType': mimeType,
        if (fileName != null) 'fileName': fileName,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
        if (durationMs != null) 'durationMs': durationMs,
        if (caption != null && caption!.isNotEmpty) 'caption': caption,
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        if (label != null) 'label': label,
        if (gifUrl != null) 'gifUrl': gifUrl,
        if (gifPreviewUrl != null) 'gifPreviewUrl': gifPreviewUrl,
        if (gifTitle != null) 'gifTitle': gifTitle,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
      });

  static RichPayloadMeta? tryParse(String? raw) {
    if (raw == null || raw.isEmpty || !raw.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return RichPayloadMeta(
        mediaKey: decoded['mediaKey'] as String?,
        mediaNonce: decoded['mediaNonce'] as String?,
        mimeType: decoded['mimeType'] as String?,
        fileName: decoded['fileName'] as String?,
        sizeBytes: (decoded['sizeBytes'] as num?)?.toInt(),
        durationMs: (decoded['durationMs'] as num?)?.toInt(),
        caption: decoded['caption'] as String?,
        lat: (decoded['lat'] as num?)?.toDouble(),
        lng: (decoded['lng'] as num?)?.toDouble(),
        label: decoded['label'] as String?,
        gifUrl: decoded['gifUrl'] as String?,
        gifPreviewUrl: decoded['gifPreviewUrl'] as String?,
        gifTitle: decoded['gifTitle'] as String?,
        width: (decoded['width'] as num?)?.toInt(),
        height: (decoded['height'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Monochrome document/archive card with encrypted fetch + `open_filex` launch.
class FileMessageBubble extends ConsumerStatefulWidget {
  const FileMessageBubble({
    super.key,
    required this.message,
    required this.isOutgoing,
  });

  final LocalMessage message;
  final bool isOutgoing;

  @override
  ConsumerState<FileMessageBubble> createState() => _FileMessageBubbleState();
}

class _FileMessageBubbleState extends ConsumerState<FileMessageBubble> {
  bool _opening = false;
  bool _failed = false;

  Future<void> _openFile() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _failed = false;
    });
    try {
      final path = await ref
          .read(chatRepositoryProvider)
          .ensureLocalDecryptedMedia(widget.message);
      final result = await OpenFilex.open(path);
      if (result.type != ResultType.done && mounted) {
        final msg = result.message.trim();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              msg.isNotEmpty ? msg : 'No app available to open this file.',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final meta = RichPayloadMeta.tryParse(widget.message.plaintext);
    final name = meta?.fileName ?? 'Document';
    final rawExt = p.extension(name).replaceFirst('.', '').toUpperCase();
    final ext = rawExt.isEmpty ? 'FILE' : rawExt.substring(0, rawExt.length > 4 ? 4 : rawExt.length);
    final sizeLabel = meta?.sizeBytes != null ? formatBytes(meta!.sizeBytes!) : 'Encrypted file';

    final fg = widget.isOutgoing ? c.bubbleOutgoingInk : c.bubbleIncomingInk;
    final metaFg = widget.isOutgoing ? c.bubbleOutgoingMeta : c.bubbleIncomingMeta;

    return GestureDetector(
      onTap: _openFile,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 200, maxWidth: 260),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: fg.withValues(alpha: 0.16)),
              ),
              alignment: Alignment.center,
              child: _opening
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.7,
                        valueColor: AlwaysStoppedAnimation<Color>(fg),
                      ),
                    )
                  : Text(
                      ext,
                      style: VoidTypography.micro.copyWith(
                        color: fg,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VoidTypography.meta.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _failed ? 'Tap to retry download' : sizeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VoidTypography.micro.copyWith(color: metaFg),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              widget.message.mediaLocalPath != null
                  ? Icons.open_in_new_rounded
                  : Icons.download_rounded,
              size: 17,
              color: metaFg,
            ),
          ],
        ),
      ),
    );
  }
}

/// Encrypted inline video bubble with fullscreen `video_player` modal.
class VideoMessageBubble extends ConsumerStatefulWidget {
  const VideoMessageBubble({
    super.key,
    required this.message,
    required this.isOutgoing,
  });

  final LocalMessage message;
  final bool isOutgoing;

  @override
  ConsumerState<VideoMessageBubble> createState() => _VideoMessageBubbleState();
}

class _VideoMessageBubbleState extends ConsumerState<VideoMessageBubble> {
  bool _loading = false;
  bool _failed = false;

  Future<void> _playVideo() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final path = await ref
          .read(chatRepositoryProvider)
          .ensureLocalDecryptedMedia(widget.message);
      if (!mounted) return;
      setState(() => _loading = false);
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => _FullscreenVideoPlayer(filePath: path),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final meta = RichPayloadMeta.tryParse(widget.message.plaintext);
    final durLabel = meta?.durationMs != null && meta!.durationMs! > 0
        ? ChatTimeFormat.formatDuration(Duration(milliseconds: meta.durationMs!))
        : 'VIDEO';

    return GestureDetector(
      onTap: _playVideo,
      child: Container(
        width: 220,
        height: 146,
        decoration: BoxDecoration(
          color: const Color(0xFF101010),
          borderRadius: BorderRadius.circular(VoidRadii.md),
          border: Border.all(color: const Color(0xFF282828)),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
              ),
              alignment: Alignment.center,
              child: _loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : Icon(
                      _failed ? Icons.refresh_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 26,
                    ),
            ),
            Positioned(
              left: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xCC000000),
                  borderRadius: VoidRadii.pillAll,
                ),
                child: Text(
                  _failed ? 'Retry' : durLabel,
                  style: VoidTypography.micro.copyWith(
                    color: Colors.white,
                    fontSize: 10,
                  ),
                ),
              ),
            ),
            if (meta?.fileName != null)
              const Positioned(
                right: 8,
                top: 8,
                child: Icon(
                  Icons.videocam_outlined,
                  size: 16,
                  color: Colors.white70,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FullscreenVideoPlayer extends StatefulWidget {
  const _FullscreenVideoPlayer({required this.filePath});

  final String filePath;

  @override
  State<_FullscreenVideoPlayer> createState() => _FullscreenVideoPlayerState();
}

class _FullscreenVideoPlayerState extends State<_FullscreenVideoPlayer> {
  late final VideoPlayerController _controller =
      VideoPlayerController.file(File(widget.filePath));
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    await _controller.initialize();
    await _controller.setLooping(true);
    await _controller.play();
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        shape: const Border(),
        leading: IconButton(
          icon: const Icon(Icons.close_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Center(
        child: !_ready
            ? const CircularProgressIndicator(
                strokeWidth: 1.8,
                valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
              )
            : GestureDetector(
                onTap: () {
                  setState(() {
                    if (_controller.value.isPlaying) {
                      _controller.pause();
                    } else {
                      _controller.play();
                    }
                  });
                },
                child: AspectRatio(
                  aspectRatio: _controller.value.aspectRatio,
                  child: VideoPlayer(_controller),
                ),
              ),
      ),
    );
  }
}

/// Architectural monochrome location card with coordinate crosshair grid.
class LocationMessageBubble extends StatelessWidget {
  const LocationMessageBubble({
    super.key,
    required this.message,
    required this.isOutgoing,
  });

  final LocalMessage message;
  final bool isOutgoing;

  Future<void> _openInMaps(double lat, double lng, String? label) async {
    final q = Uri.encodeComponent(label ?? '$lat,$lng');
    final uri = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=$lat,$lng($q)',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final meta = RichPayloadMeta.tryParse(message.plaintext);
    final lat = meta?.lat ?? 0.0;
    final lng = meta?.lng ?? 0.0;
    final label = meta?.label ?? 'Shared location';
    final fg = isOutgoing ? c.bubbleOutgoingInk : c.bubbleIncomingInk;
    final metaFg = isOutgoing ? c.bubbleOutgoingMeta : c.bubbleIncomingMeta;

    return GestureDetector(
      onTap: () => unawaited(_openInMaps(lat, lng, label)),
      child: SizedBox(
        width: 224,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                height: 108,
                width: double.infinity,
                child: CustomPaint(
                  painter: _CoordGridPainter(
                    bgColor: fg.withValues(alpha: 0.07),
                    lineColor: fg.withValues(alpha: 0.14),
                  ),
                  child: Center(
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: fg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.location_on_rounded,
                        size: 18,
                        color: isOutgoing ? c.bubbleOutgoing : c.bubbleIncoming,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: VoidTypography.meta.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
              style: VoidTypography.mono.copyWith(
                color: metaFg,
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CoordGridPainter extends CustomPainter {
  const _CoordGridPainter({
    required this.bgColor,
    required this.lineColor,
  });

  final Color bgColor;
  final Color lineColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bgColor);
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = 1;
    const step = 22.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CoordGridPainter oldDelegate) =>
      oldDelegate.bgColor != bgColor || oldDelegate.lineColor != lineColor;
}

/// Renders an animated GIF message cleanly inline.
class GifMessageBubble extends StatelessWidget {
  const GifMessageBubble({
    super.key,
    required this.message,
  });

  final LocalMessage message;

  @override
  Widget build(BuildContext context) {
    final meta = RichPayloadMeta.tryParse(message.plaintext);
    final url = meta?.gifUrl ?? meta?.gifPreviewUrl ?? '';
    if (url.isEmpty) {
      return const SizedBox(
        width: 180,
        height: 120,
        child: Center(child: Icon(Icons.gif_box_outlined, size: 28)),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        children: [
          CachedNetworkImage(
            imageUrl: url,
            width: 220,
            height: 165,
            fit: BoxFit.cover,
            placeholder: (_, _) => Container(
              width: 220,
              height: 165,
              color: const Color(0xFF181818),
              alignment: Alignment.center,
              child: const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 1.7,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
                ),
              ),
            ),
            errorWidget: (_, _, _) => Container(
              width: 220,
              height: 165,
              color: const Color(0xFF181818),
              alignment: Alignment.center,
              child: const Icon(Icons.broken_image_outlined, color: Colors.white54),
            ),
          ),
          Positioned(
            left: 6,
            bottom: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xB3000000),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'GIF',
                style: VoidTypography.micro.copyWith(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
