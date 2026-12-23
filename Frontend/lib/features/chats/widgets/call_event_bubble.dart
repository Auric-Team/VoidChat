import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_typography.dart';
import '../chat_models.dart';

/// Original VoidChat architectural call timeline card rendered inside chat threads
/// for `kind: 'call'` events with one-tap callback.
class CallEventBubble extends StatelessWidget {
  const CallEventBubble({
    super.key,
    required this.meta,
    required this.selfId,
    required this.createdAtMs,
    this.onCallback,
    this.onLongPress,
  });

  final CallEventMeta meta;
  final String? selfId;
  final int createdAtMs;
  final VoidCallback? onCallback;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final isMissed = meta.isMissedFor(selfId);
    final isOutgoing = meta.isOutgoing(selfId);
    final title = meta.titleFor(selfId);

    final IconData glyph;
    if (isMissed) {
      glyph = Icons.call_missed_rounded;
    } else if (meta.outcome == 'declined' || meta.outcome == 'busy') {
      glyph = isOutgoing ? Icons.call_missed_outgoing_rounded : Icons.call_end_rounded;
    } else if (meta.isVideo) {
      glyph = Icons.videocam_outlined;
    } else {
      glyph = isOutgoing ? Icons.call_made_rounded : Icons.call_received_rounded;
    }

    final glyphColor = isMissed ? c.destructive : c.inkPrimary;
    final accentBorder = isMissed
        ? c.destructive.withValues(alpha: 0.36)
        : c.borderStrong;

    final String statusPart;
    if (meta.outcome == 'completed' && meta.durationSeconds > 0) {
      statusPart = meta.formattedDuration;
    } else if (isMissed) {
      statusPart = 'Missed';
    } else if (meta.outcome == 'declined') {
      statusPart = 'Declined';
    } else if (meta.outcome == 'cancelled') {
      statusPart = 'Cancelled';
    } else if (meta.outcome == 'busy') {
      statusPart = 'Busy';
    } else {
      statusPart = isOutgoing ? 'Outgoing' : 'Incoming';
    }

    final timePart = ChatTimeFormat.bubbleTimestamp(createdAtMs);

    return Align(
      alignment: Alignment.center,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          constraints: const BoxConstraints(minWidth: 232, maxWidth: 296),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: c.surface1,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accentBorder, width: 1),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: isMissed
                      ? c.destructive.withValues(alpha: 0.10)
                      : c.surface2,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isMissed
                        ? c.destructive.withValues(alpha: 0.28)
                        : c.border,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(glyph, size: 18, color: glyphColor),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VoidTypography.body.copyWith(
                        color: isMissed ? c.destructive : c.inkPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$statusPart · $timePart',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VoidTypography.micro.copyWith(
                        color: c.inkMuted,
                        fontSize: 11,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (onCallback != null) ...[
                const SizedBox(width: 8),
                Material(
                  color: c.surface2,
                  shape: CircleBorder(
                    side: BorderSide(color: c.borderStrong, width: 1),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onCallback!();
                    },
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: Icon(
                        meta.isVideo
                            ? Icons.videocam_outlined
                            : Icons.call_outlined,
                        size: 17,
                        color: c.inkPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
