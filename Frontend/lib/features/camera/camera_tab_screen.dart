import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';

/// Monochrome Phase-2-ready Camera/Snap tab shell.
/// Ready to bind live camera preview & view-once snap capture pipeline.
class CameraTabScreen extends StatefulWidget {
  const CameraTabScreen({super.key});

  @override
  State<CameraTabScreen> createState() => _CameraTabScreenState();
}

class _CameraTabScreenState extends State<CameraTabScreen> {
  bool _flashEnabled = false;
  bool _frontLens = false;

  void _showPendingCaptureNote() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Camera capture is unavailable in this build. Send photos from Chats.'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.lg),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  VoidIconButton(
                    icon: _flashEnabled
                        ? Icons.flash_on_rounded
                        : Icons.flash_off_rounded,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Flash',
                    onPressed: () {
                      setState(() => _flashEnabled = !_flashEnabled);
                    },
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: VoidSpacing.md,
                      vertical: VoidSpacing.xs + 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      borderRadius: VoidRadii.pillAll,
                      border: Border.all(color: const Color(0xFF262626)),
                    ),
                    child: Text(
                      _frontLens ? 'FRONT' : 'REAR',
                      style: VoidTypography.micro.copyWith(
                        color: const Color(0xFFF5F5F5),
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.cameraswitch_outlined,
                    bordered: true,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Switch camera',
                    onPressed: () {
                      setState(() => _frontLens = !_frontLens);
                    },
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.lg),
              Expanded(
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0A0A),
                    borderRadius: VoidRadii.lgAll,
                    border: Border.all(color: const Color(0xFF1F1F1F)),
                  ),
                  alignment: Alignment.center,
                  child: Padding(
                    padding: const EdgeInsets.all(VoidSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.camera_alt_outlined,
                          size: 32,
                          color: Color(0xFF8E8E93),
                        ),
                        const SizedBox(height: VoidSpacing.md),
                        Text(
                          'View-once snaps ready',
                          style: VoidTypography.title.copyWith(
                            color: const Color(0xFFF5F5F5),
                          ),
                        ),
                        const SizedBox(height: VoidSpacing.xs + 2),
                        Text(
                          'Live camera preview and disappearing snap timers are coming soon.',
                          style: VoidTypography.meta.copyWith(
                            color: const Color(0xFF8E8E93),
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  VoidIconButton(
                    icon: Icons.chat_bubble_outline_rounded,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Go to chats',
                    onPressed: () => context.go('/chats'),
                  ),
                  GestureDetector(
                    onTap: _showPendingCaptureNote,
                    child: Container(
                      width: 72,
                      height: 72,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                      ),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                  VoidIconButton(
                    icon: Icons.photo_library_outlined,
                    bordered: true,
                    size: 46,
                    color: Colors.white,
                    backgroundColor: const Color(0xFF141414),
                    tooltip: 'Open chats to share media',
                    onPressed: () => context.go('/chats'),
                  ),
                ],
              ),
              const SizedBox(height: VoidSpacing.sm),
              Text(
                'Hold to record video · Tap to snap',
                style: VoidTypography.micro.copyWith(color: c.inkMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
