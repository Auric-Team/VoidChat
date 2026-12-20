import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_typography.dart';
import '../../../core/db/app_database.dart';
import '../chat_models.dart';
import '../chat_repository.dart';

class EncryptedImageBubble extends ConsumerStatefulWidget {
  const EncryptedImageBubble({
    super.key,
    required this.message,
    required this.isOutgoing,
  });

  final LocalMessage message;
  final bool isOutgoing;

  @override
  ConsumerState<EncryptedImageBubble> createState() =>
      _EncryptedImageBubbleState();
}

class _EncryptedImageBubbleState extends ConsumerState<EncryptedImageBubble> {
  String? _localPath;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant EncryptedImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.mediaLocalPath != widget.message.mediaLocalPath ||
        oldWidget.message.mediaId != widget.message.mediaId) {
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final existing = widget.message.mediaLocalPath;
    if (existing != null && File(existing).existsSync()) {
      if (mounted) {
        setState(() {
          _localPath = existing;
          _failed = false;
        });
      }
      return;
    }

    if (widget.message.mediaId == null) {
      if (mounted) setState(() => _failed = true);
      return;
    }

    if (mounted) {
      setState(() {
        _failed = false;
      });
    }

    try {
      final path = await ref
          .read(chatRepositoryProvider)
          .ensureLocalDecryptedMedia(widget.message);
      if (!mounted) return;
      setState(() {
        _localPath = path;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
      });
    }
  }

  void _openViewer(String path) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.94),
      builder: (ctx) => GestureDetector(
        onTap: () => Navigator.of(ctx).pop(),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            shape: const Border(),
            leading: IconButton(
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ),
          body: Center(
            child: InteractiveViewer(
              child: Image.file(
                File(path),
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final meta = EncryptedMediaPayloadMeta.tryParse(widget.message.plaintext);
    final caption = meta?.caption?.trim();
    final ink = widget.isOutgoing ? c.bubbleOutgoingInk : c.bubbleIncomingInk;

    Widget content;
    if (_localPath != null) {
      content = GestureDetector(
        onTap: () => _openViewer(_localPath!),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(VoidRadii.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 240,
              maxHeight: 280,
              minWidth: 160,
              minHeight: 120,
            ),
            child: Image.file(
              File(_localPath!),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _placeholder(c, ink, failed: true),
            ),
          ),
        ),
      );
    } else {
      content = _placeholder(c, ink, failed: _failed);
    }

    if (caption == null || caption.isEmpty) return content;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        content,
        const SizedBox(height: VoidSpacing.xs + 2),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: VoidSpacing.xs),
          child: Text(
            caption,
            style: VoidTypography.body.copyWith(color: ink),
          ),
        ),
      ],
    );
  }

  Widget _placeholder(VoidColors c, Color ink, {required bool failed}) {
    return GestureDetector(
      onTap: failed ? _resolve : null,
      child: Container(
        width: 220,
        height: 150,
        decoration: BoxDecoration(
          color: widget.isOutgoing
              ? c.inkInverse.withValues(alpha: 0.08)
              : c.surface3,
          borderRadius: BorderRadius.circular(VoidRadii.md),
          border: Border.all(
            color: widget.isOutgoing
                ? c.inkInverse.withValues(alpha: 0.14)
                : c.border,
          ),
        ),
        alignment: Alignment.center,
        child: failed
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.refresh_rounded, size: 22, color: ink),
                  const SizedBox(height: VoidSpacing.xs),
                  Text(
                    'Tap to decrypt photo',
                    style: VoidTypography.micro.copyWith(color: ink),
                  ),
                ],
              )
            : SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 1.75,
                  valueColor: AlwaysStoppedAnimation<Color>(ink),
                ),
              ),
      ),
    );
  }
}
