import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/void_colors.dart';
import '../../../core/skydive/skydive_controller.dart';

/// Signature OLED monochrome geometric Bot Orb for VoidChat Skydive.
///
/// Sits cleanly on the Chats homescreen:
/// - Single tap activates / opens Skydive Studio.
/// - Long-press activates immediate voice listening.
/// - Subtle orbital ring pulse when active, listening, or awaiting approval.
class VoidBotOrb extends StatefulWidget {
  const VoidBotOrb({
    super.key,
    required this.onTap,
    this.onLongPress,
    this.size = 56,
    this.isConnected = false,
    this.isActive = false,
    this.isListening = false,
    this.needsAttention = false,
    this.tooltip = 'Skydive Agent',
  });

  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final double size;
  final bool isConnected;
  final bool isActive;
  final bool isListening;
  final bool needsAttention;
  final String tooltip;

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
      duration: const Duration(milliseconds: 1800),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final Color? statusDotColor = widget.needsAttention
        ? c.destructive
        : (widget.isListening || widget.isActive || widget.isConnected
            ? c.online
            : null);

    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        label: widget.tooltip,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.mediumImpact();
            widget.onTap();
          },
          onLongPress: widget.onLongPress == null
              ? null
              : () {
                  HapticFeedback.heavyImpact();
                  widget.onLongPress!();
                },
          child: SizedBox(
            width: widget.size + 8,
            height: widget.size + 8,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (_, _) {
                return CustomPaint(
                  painter: _VoidBotOrbPainter(
                    phase: _pulse.value,
                    isAnimating: _shouldAnimate,
                    isListening: widget.isListening,
                    needsAttention: widget.needsAttention,
                    isDark: isDark,
                    coreColor: isDark ? c.surface1 : c.accent,
                    ringColor: widget.needsAttention
                        ? c.destructive
                        : (widget.isActive || widget.isListening
                            ? c.online
                            : c.borderStrong),
                    inkColor: isDark ? c.inkPrimary : c.accentInk,
                    accentDotColor: statusDotColor,
                    canvasColor: c.canvas,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _VoidBotOrbPainter extends CustomPainter {
  const _VoidBotOrbPainter({
    required this.phase,
    required this.isAnimating,
    required this.isListening,
    required this.needsAttention,
    required this.isDark,
    required this.coreColor,
    required this.ringColor,
    required this.inkColor,
    required this.accentDotColor,
    required this.canvasColor,
  });

  final double phase;
  final bool isAnimating;
  final bool isListening;
  final bool needsAttention;
  final bool isDark;
  final Color coreColor;
  final Color ringColor;
  final Color inkColor;
  final Color? accentDotColor;
  final Color canvasColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final orbRadius = (math.min(size.width, size.height) - 8) / 2;

    // 1. Subtle breathing radar halo when active/listening/needs attention.
    if (isAnimating) {
      final haloRadius = orbRadius + (phase * 6.5);
      final haloAlpha = ((1.0 - phase) * 0.55).clamp(0.0, 1.0);
      final haloPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25
        ..color = ringColor.withValues(alpha: haloAlpha);
      canvas.drawCircle(center, haloRadius, haloPaint);
    }

    // 2. Solid monochrome core circle.
    final corePaint = Paint()
      ..style = PaintingStyle.fill
      ..color = coreColor;
    canvas.drawCircle(center, orbRadius, corePaint);

    // 3. Outer 1.25px crisp hairline ring.
    final outerRing = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35
      ..color = ringColor;
    canvas.drawCircle(center, orbRadius, outerRing);

    // 4. Inner segmented orbital precision arc.
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round
      ..color = inkColor.withValues(alpha: 0.24);
    final innerRect = Rect.fromCircle(center: center, radius: orbRadius * 0.78);
    final spin = isAnimating ? phase * math.pi * 2 : 0.0;
    canvas.drawArc(innerRect, spin - 0.6, 1.5, false, arcPaint);
    canvas.drawArc(innerRect, spin + math.pi - 0.6, 1.5, false, arcPaint);

    // 5. Minimalist geometric Bot Visor + Twin Aperture Eyes + Antenna Spark.
    final visorW = orbRadius * 1.08;
    final visorH = orbRadius * 0.66;
    final visorRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(center.dx, center.dy + orbRadius * 0.06),
        width: visorW,
        height: visorH,
      ),
      Radius.circular(visorH * 0.48),
    );
    final visorStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = inkColor;
    canvas.drawRRect(visorRect, visorStroke);

    // Top antenna stem + dot
    final stemBottom = visorRect.top;
    final stemTop = visorRect.top - orbRadius * 0.22;
    canvas.drawLine(
      Offset(center.dx, stemBottom),
      Offset(center.dx, stemTop),
      Paint()
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round
        ..color = inkColor.withValues(alpha: 0.85),
    );
    canvas.drawCircle(
      Offset(center.dx, stemTop - 1.5),
      orbRadius * 0.08,
      Paint()..color = isListening ? ringColor : inkColor,
    );

    // Twin monochrome aperture eyes (elongate slightly when listening).
    final eyeOffsetX = visorW * 0.22;
    final eyeY = visorRect.center.dy;
    final eyeW = orbRadius * 0.14;
    final eyeH = isListening
        ? orbRadius * (0.18 + 0.1 * math.sin(phase * math.pi * 2).abs())
        : orbRadius * 0.20;
    final eyePaint = Paint()
      ..style = PaintingStyle.fill
      ..color = needsAttention ? ringColor : inkColor;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(center.dx - eyeOffsetX, eyeY),
          width: eyeW,
          height: eyeH,
        ),
        Radius.circular(eyeW),
      ),
      eyePaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(center.dx + eyeOffsetX, eyeY),
          width: eyeW,
          height: eyeH,
        ),
        Radius.circular(eyeW),
      ),
      eyePaint,
    );

    // 6. Crisp functional status dot at top-right when connected/active.
    if (accentDotColor != null) {
      final dotPos = Offset(
        center.dx + orbRadius * 0.72,
        center.dy - orbRadius * 0.72,
      );
      canvas.drawCircle(dotPos, 5.2, Paint()..color = canvasColor);
      canvas.drawCircle(dotPos, 3.6, Paint()..color = accentDotColor!);
    }
  }

  @override
  bool shouldRepaint(covariant _VoidBotOrbPainter old) {
    return old.phase != phase ||
        old.isAnimating != isAnimating ||
        old.isListening != isListening ||
        old.needsAttention != needsAttention ||
        old.coreColor != coreColor ||
        old.ringColor != ringColor ||
        old.accentDotColor != accentDotColor;
  }
}

/// Touch-transparent in-app Guide/Draw overlay for iOS and non-Accessibility sessions.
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
    if (raw == null || raw.trim().isEmpty) return const Color(0xFF22C55E);
    final t = raw.trim().toLowerCase();
    return switch (t) {
      'red' => const Color(0xFFEF4444),
      'green' || 'mint' => const Color(0xFF22C55E),
      'blue' => const Color(0xFF3B82F6),
      'yellow' => const Color(0xFFEAB308),
      'orange' => const Color(0xFFF97316),
      'white' => const Color(0xFFF5F5F5),
      _ => _tryHex(t) ?? const Color(0xFF22C55E),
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
        ..strokeWidth = 2.2
        ..color = color;
      final fill = Paint()
        ..style = PaintingStyle.fill
        ..color = color.withValues(alpha: 0.14);

      switch (m.shape) {
        case 'rect':
        case 'box':
        case 'highlight':
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(m.x * sx, m.y * sy, m.w * sx, m.h * sy),
            const Radius.circular(10),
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
            Rect.fromLTWH(m.x * sx, m.y * sy, math.max(m.w * sx, 80), math.max(m.h * sy, 40)),
            const Radius.circular(10),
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
