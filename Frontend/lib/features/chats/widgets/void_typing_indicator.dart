import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme/void_colors.dart';
import '../../../app/theme/void_typography.dart';

/// Original VoidChat typing indicator: a compact monochrome 3-bar kinetic
/// waveform pulse pill (no generic bouncing dots).
class VoidTypingIndicator extends StatefulWidget {
  const VoidTypingIndicator({super.key});

  @override
  State<VoidTypingIndicator> createState() => _VoidTypingIndicatorState();
}

class _VoidTypingIndicatorState extends State<VoidTypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _barFactor(double t, double phase) {
    final wave = 0.5 + 0.5 * math.sin((t * 2 * math.pi) - phase);
    return 0.30 + (wave * 0.70);
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(top: VoidSpacing.sm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: c.bubbleIncoming,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(VoidRadii.bubble),
            topRight: Radius.circular(VoidRadii.bubble),
            bottomRight: Radius.circular(VoidRadii.bubble),
            bottomLeft: Radius.circular(5),
          ),
          border: Border.all(color: c.border, width: 1),
        ),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = _controller.value;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PulseBar(
                  heightFactor: _barFactor(t, 0.0),
                  color: c.inkPrimary,
                ),
                const SizedBox(width: 4),
                _PulseBar(
                  heightFactor: _barFactor(t, 0.85),
                  color: c.inkPrimary.withValues(alpha: 0.82),
                ),
                const SizedBox(width: 4),
                _PulseBar(
                  heightFactor: _barFactor(t, 1.7),
                  color: c.inkPrimary.withValues(alpha: 0.65),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _PulseBar extends StatelessWidget {
  const _PulseBar({
    required this.heightFactor,
    required this.color,
  });

  final double heightFactor;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final h = 14.0 * heightFactor;
    return SizedBox(
      width: 3,
      height: 16,
      child: Center(
        child: Container(
          width: 3,
          height: h.clamp(4.0, 14.0),
          decoration: BoxDecoration(
            color: color,
            borderRadius: VoidRadii.pillAll,
          ),
        ),
      ),
    );
  }
}
