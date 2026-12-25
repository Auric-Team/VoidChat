import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/void_colors.dart';
import '../../../core/skydive/skydive_controller.dart';

/// Minimalist OLED monochrome geometric Skydive signal mark.
///
/// Architectural replacement for cartoonish robot faces/glow orbs:
/// - Crisp 1px hairline circular frame
/// - 3 centered vertical acoustic/command bars (subtle phase motion only when active/listening)
/// - Functional corner status dot when connected, active, or awaiting confirmation.
class VoidBotOrb extends StatefulWidget {
  const VoidBotOrb({
    super.key,
    required this.onTap,
    this.onLongPress,
    this.size = 34,
    this.isConnected = false,
    this.isActive = false,
    this.isListening = false,
    this.needsAttention = false,
    this.tooltip = 'Void Agent',
    this.showStatusDot = true,
  });

  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final double size;
  final bool isConnected;
  final bool isActive;
  final bool isListening;
  final bool needsAttention;
  final String tooltip;
  final bool showStatusDot;

  @override
  State<VoidBotOrb> createState() => _VoidBotOrbState();
}

class _VoidBotOrbState extends State<VoidBotOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  bool get _shouldAnimate =>
      widget.isActive || widget.isListening || widget.needsAttention;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (_shouldAnimate) {
      _pulse.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant VoidBotOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shouldAnimate && !_pulse.isAnimating) {
      _pulse.repeat();
    } else if (!_shouldAnimate && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final borderColor = widget.needsAttention
        ? c.destructive
        : ((widget.isActive || widget.isListening)
            ? c.inkPrimary
            : c.borderStrong);
    final barColor = widget.needsAttention ? c.destructive : c.inkPrimary;
    final dotColor = widget.needsAttention
        ? c.destructive
        : ((widget.isActive || widget.isListening || widget.isConnected)
            ? c.online
            : null);

    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        label: widget.tooltip,
        child: Material(
          color: c.surface2,
          shape: CircleBorder(
            side: BorderSide(color: borderColor, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onTap();
            },
            onLongPress: widget.onLongPress == null
                ? null
                : () {
                    HapticFeedback.mediumImpact();
                    widget.onLongPress!();
                  },
            child: SizedBox(
              width: widget.size,
              height: widget.size,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AnimatedBuilder(
                    animation: _pulse,
                    builder: (_, _) {
                      final t = _pulse.value * math.pi * 2;
                      final unit = widget.size * 0.14;
                      final h1 = _shouldAnimate
                          ? unit * (1.2 + 0.9 * math.sin(t).abs())
                          : unit * 1.4;
                      final h2 = _shouldAnimate
                          ? unit * (2.0 + 1.1 * math.sin(t + 1.1).abs())
                          : unit * 2.5;
                      final h3 = _shouldAnimate
                          ? unit * (1.2 + 0.9 * math.sin(t + 2.2).abs())
                          : unit * 1.4;
                      final barW = (widget.size * 0.07).clamp(1.8, 3.0);
                      final gap = (widget.size * 0.075).clamp(2.0, 4.0);

                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _SignalBar(width: barW, height: h1, color: barColor),
                          SizedBox(width: gap),
                          _SignalBar(width: barW, height: h2, color: barColor),
                          SizedBox(width: gap),
                          _SignalBar(width: barW, height: h3, color: barColor),
                        ],
                      );
                    },
                  ),
                  if (widget.showStatusDot && dotColor != null && widget.size >= 30)
                    Positioned(
                      right: widget.size * 0.14,
                      top: widget.size * 0.14,
                      child: Container(
                        width: (widget.size * 0.16).clamp(4.5, 6.5),
                        height: (widget.size * 0.16).clamp(4.5, 6.5),
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SignalBar extends StatelessWidget {
  const _SignalBar({
    required this.width,
    required this.height,
    required this.color,
  });

  final double width;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(width),
      ),
    );
  }
}

/// Touch-transparent in-app Guide/Draw overlay using restrained monochrome/functional hairlines.
class SkydiveInAppOverlay extends StatelessWidget {
  const SkydiveInAppOverlay({
    super.key,
    required this.marks,
  });

  final List<SkydiveInAppMark> marks;

  @override
  Widget build(BuildContext context) {
    if (marks.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: true,
      child: CustomPaint(
        size: Size.infinite,
        painter: _SkydiveInAppOverlayPainter(marks: marks),
      ),
    );
  }
}

class _SkydiveInAppOverlayPainter extends CustomPainter {
  const _SkydiveInAppOverlayPainter({required this.marks});

  final List<SkydiveInAppMark> marks;

  Color _parseColor(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const Color(0xFFE5E5E5);
    final t = raw.trim().toLowerCase();
    return switch (t) {
      'red' => const Color(0xFFEF4444),
      'green' || 'mint' => const Color(0xFF22C55E),
      'white' => const Color(0xFFF5F5F5),
      _ => _tryHex(t) ?? const Color(0xFFE5E5E5),
    };
  }

  Color? _tryHex(String raw) {
    final cleaned = raw.replaceFirst('#', '');
    if (cleaned.length == 6) {
      final v = int.tryParse('FF$cleaned', radix: 16);
      return v != null ? Color(v) : null;
    }
    if (cleaned.length == 8) {
      final v = int.tryParse(cleaned, radix: 16);
      return v != null ? Color(v) : null;
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final m in marks) {
      final sx = m.frameWidth > 0 ? size.width / m.frameWidth : 1.0;
      final sy = m.frameHeight > 0 ? size.height / m.frameHeight : 1.0;
      final color = _parseColor(m.colorHex);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.75
        ..color = color;
      final fill = Paint()
        ..style = PaintingStyle.fill
        ..color = color.withValues(alpha: 0.08);

      switch (m.shape) {
        case 'rect':
        case 'box':
        case 'highlight':
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(m.x * sx, m.y * sy, m.w * sx, m.h * sy),
            const Radius.circular(8),
          );
          canvas.drawRRect(rect, fill);
          canvas.drawRRect(rect, stroke);
        case 'circle':
          final center = Offset(m.x * sx, m.y * sy);
          final radius = (m.r * math.min(sx, sy)).clamp(12.0, 96.0);
          canvas.drawCircle(center, radius, fill);
          canvas.drawCircle(center, radius, stroke);
        case 'line':
        case 'arrow':
          canvas.drawLine(
            Offset(m.x * sx, m.y * sy),
            Offset(m.x2 * sx, m.y2 * sy),
            stroke,
          );
        default:
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(
              m.x * sx,
              m.y * sy,
              math.max(m.w * sx, 80),
              math.max(m.h * sy, 40),
            ),
            const Radius.circular(8),
          );
          canvas.drawRRect(rect, fill);
          canvas.drawRRect(rect, stroke);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SkydiveInAppOverlayPainter old) =>
      old.marks != marks;
}
