import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_typography.dart';
import '../../../core/db/app_database.dart';
import '../chat_models.dart';
import '../chat_repository.dart';

class VoiceNoteBubble extends ConsumerStatefulWidget {
  const VoiceNoteBubble({
    super.key,
    required this.message,
    required this.isOutgoing,
  });

  final LocalMessage message;
  final bool isOutgoing;

  @override
  ConsumerState<VoiceNoteBubble> createState() => _VoiceNoteBubbleState();
}

class _VoiceNoteBubbleState extends ConsumerState<VoiceNoteBubble> {
  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;

  bool _loading = false;
  bool _failed = false;
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _total = Duration.zero;

  @override
  void initState() {
    super.initState();
    final meta = EncryptedMediaPayloadMeta.tryParse(widget.message.plaintext);
    if (meta?.durationMs != null && meta!.durationMs! > 0) {
      _total = Duration(milliseconds: meta.durationMs!);
    }
  }

  @override
  void dispose() {
    unawaited(_stateSub?.cancel());
    unawaited(_posSub?.cancel());
    unawaited(_player?.dispose());
    super.dispose();
  }

  Future<void> _togglePlay() async {
    if (_loading) return;

    if (_player != null && _isPlaying) {
      await _player!.pause();
      return;
    }

    if (_player != null && !_isPlaying) {
      if (_player!.processingState == ProcessingState.completed) {
        await _player!.seek(Duration.zero);
      }
      await _player!.play();
      return;
    }

    setState(() {
      _loading = true;
      _failed = false;
    });

    try {
      final path = await ref
          .read(chatRepositoryProvider)
          .ensureLocalDecryptedMedia(widget.message);
      if (!File(path).existsSync()) {
        throw StateError('Decrypted voice file missing.');
      }

      final player = AudioPlayer();
      _player = player;

      _stateSub = player.playerStateStream.listen((state) {
        if (!mounted) return;
        setState(() {
          _isPlaying = state.playing &&
              state.processingState != ProcessingState.completed;
          if (state.processingState == ProcessingState.completed) {
            _position = Duration.zero;
          }
        });
      });

      _posSub = player.positionStream.listen((pos) {
        if (!mounted) return;
        setState(() => _position = pos);
      });

      final dur = await player.setFilePath(path);
      if (mounted) {
        setState(() {
          if (dur != null && dur > Duration.zero) _total = dur;
          _loading = false;
        });
      }
      await player.play();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final fg = widget.isOutgoing ? c.bubbleOutgoingInk : c.bubbleIncomingInk;
    final metaColor =
        widget.isOutgoing ? c.bubbleOutgoingMeta : c.bubbleIncomingMeta;
    final progress = _total.inMilliseconds > 0
        ? (_position.inMilliseconds / _total.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return SizedBox(
      width: 210,
      child: Row(
        children: [
          GestureDetector(
            onTap: _togglePlay,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: _loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.75,
                        valueColor: AlwaysStoppedAnimation<Color>(fg),
                      ),
                    )
                  : Icon(
                      _failed
                          ? Icons.refresh_rounded
                          : (_isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded),
                      size: 20,
                      color: fg,
                    ),
            ),
          ),
          const SizedBox(width: VoidSpacing.sm + 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: VoidRadii.pillAll,
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    backgroundColor: fg.withValues(alpha: 0.18),
                    valueColor: AlwaysStoppedAnimation<Color>(fg),
                  ),
                ),
                const SizedBox(height: VoidSpacing.xs),
                Text(
                  _failed
                      ? 'Retry audio'
                      : ChatTimeFormat.formatDuration(
                          _isPlaying || _position > Duration.zero
                              ? _position
                              : _total,
                        ),
                  style: VoidTypography.micro.copyWith(color: metaColor),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
