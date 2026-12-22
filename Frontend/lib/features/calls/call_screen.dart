import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/calls/webrtc_call_service.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_models.dart';

/// Pure OLED architectural monochrome Ultra-HD 1:1 Voice & Video Call UI.
///
/// Features:
/// - Proper lateral mirroring (`mirror: state.isFrontCamera` for local only;
///   remote stream is always `mirror: false`).
/// - Tap the floating PiP video tile to swap self & peer full-screen views.
/// - Minimal 5-bar kinetic acoustic waveform replacing generic pulsing circles.
class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({super.key});

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveController;

  bool _chromeVisible = true;
  bool _swapLocalRemote = false;
  Offset _pipOffset = const Offset(16, 16);
  Timer? _hideChromeTimer;

  @override
  void initState() {
    super.initState();
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _hideChromeTimer?.cancel();
    _waveController.dispose();
    super.dispose();
  }

  void _toggleVideoChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
    _hideChromeTimer?.cancel();
    if (_chromeVisible) {
      _hideChromeTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _chromeVisible = false);
      });
    }
  }

  Future<void> _accept(CallState callState) async {
    final bool ok;
    if (callState.isVideo) {
      ok = await VoidPermissionService.ensureCameraAndMic(context);
    } else {
      ok = await VoidPermissionService.ensureMicrophone(context);
    }
    if (!ok || !mounted) return;
    await ref.read(callControllerProvider.notifier).acceptCall();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(callControllerProvider);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;
    final peer = state.peer;
    if (peer == null || state.phase == CallPhase.idle) {
      return const SizedBox.shrink();
    }

    if (state.isVideo &&
        (state.phase == CallPhase.connected ||
            state.phase == CallPhase.connecting ||
            state.phase == CallPhase.outgoingRinging)) {
      return _buildVideoCall(state, peer, authHeaders);
    }

    return _buildStudioAudioOrIncoming(state, peer, authHeaders);
  }

  Widget _buildStudioAudioOrIncoming(
    CallState state,
    CallPeer peer,
    Map<String, String>? authHeaders,
  ) {
    final isIncoming = state.phase == CallPhase.incomingRinging;
    final statusLabel = switch (state.phase) {
      CallPhase.incomingRinging =>
        state.isVideo ? 'INCOMING VIDEO' : 'INCOMING VOICE',
      CallPhase.outgoingRinging =>
        state.calleeOnline ? 'RINGING' : 'CALLING',
      CallPhase.connecting => 'CONNECTING',
      CallPhase.connected => ChatTimeFormat.formatDuration(state.elapsed),
      CallPhase.ended => (state.endReason ?? 'ENDED').toUpperCase(),
      CallPhase.idle => '',
    };

    return Material(
      color: Colors.black,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.xl,
            vertical: VoidSpacing.xxl,
          ),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF0E0E0E),
                  borderRadius: VoidRadii.pillAll,
                  border: Border.all(color: const Color(0xFF242424)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 11,
                      color: const Color(0xFF9E9E9E),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      state.phase == CallPhase.connected
                          ? state.connectionRoute
                          : 'E2EE · DTLS-SRTP',
                      style: VoidTypography.micro.copyWith(
                        color: const Color(0xFFC7C7C7),
                        fontSize: 10,
                        letterSpacing: 0.9,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Container(
                width: 128,
                height: 128,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF2A2A2A), width: 1),
                ),
                child: VoidAvatar(
                  displayName: peer.displayName,
                  imageUrl: peer.avatarUrl,
                  httpHeaders: authHeaders,
                  size: 118,
                ),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Text(
                peer.displayName,
                style: VoidTypography.display.copyWith(
                  color: const Color(0xFFF5F5F5),
                  fontSize: 30,
                  letterSpacing: -0.9,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                '@${peer.username}',
                style: VoidTypography.meta.copyWith(
                  color: const Color(0xFF7D7D82),
                ),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Text(
                statusLabel,
                style: VoidTypography.micro.copyWith(
                  color: const Color(0xFFCFCFCF),
                  fontSize: 13,
                  letterSpacing: state.phase == CallPhase.connected ? 0.6 : 2.2,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              const SizedBox(height: VoidSpacing.md),
              if (state.phase != CallPhase.ended)
                AnimatedBuilder(
                  animation: _waveController,
                  builder: (_, _) => _AcousticBars(
                    progress: _waveController.value,
                    active: !state.isMuted,
                  ),
                ),
              const Spacer(),
              if (isIncoming)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _CallRoundButton(
                      icon: Icons.call_end_rounded,
                      label: 'Decline',
                      backgroundColor: VoidColors.dark.destructive,
                      iconColor: Colors.white,
                      size: 66,
                      onTap: () => unawaited(
                        ref.read(callControllerProvider.notifier).declineCall(),
                      ),
                    ),
                    _CallRoundButton(
                      icon: state.isVideo
                          ? Icons.videocam_rounded
                          : Icons.call_rounded,
                      label: 'Accept',
                      backgroundColor: const Color(0xFFF5F5F5),
                      iconColor: const Color(0xFF0A0A0A),
                      size: 66,
                      onTap: () => unawaited(_accept(state)),
                    ),
                  ],
                )
              else if (state.phase != CallPhase.ended)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: VoidSpacing.lg,
                    vertical: VoidSpacing.md,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E0E0E),
                    borderRadius: BorderRadius.circular(32),
                    border: Border.all(color: const Color(0xFF222222)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _CallRoundButton(
                        icon: state.isSpeakerOn
                            ? Icons.volume_up_rounded
                            : Icons.volume_down_rounded,
                        label: 'Speaker',
                        backgroundColor: state.isSpeakerOn
                            ? const Color(0xFFF5F5F5)
                            : const Color(0xFF1B1B1B),
                        iconColor: state.isSpeakerOn
                            ? const Color(0xFF0A0A0A)
                            : Colors.white,
                        size: 54,
                        onTap: () => unawaited(
                          ref
                              .read(callControllerProvider.notifier)
                              .toggleSpeaker(),
                        ),
                      ),
                      const SizedBox(width: VoidSpacing.xl),
                      _CallRoundButton(
                        icon: state.isMuted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        label: 'Mute',
                        backgroundColor: state.isMuted
                            ? const Color(0xFFF5F5F5)
                            : const Color(0xFF1B1B1B),
                        iconColor: state.isMuted
                            ? const Color(0xFF0A0A0A)
                            : Colors.white,
                        size: 54,
                        onTap: () => unawaited(
                          ref
                              .read(callControllerProvider.notifier)
                              .toggleMute(),
                        ),
                      ),
                      const SizedBox(width: VoidSpacing.xl),
                      _CallRoundButton(
                        icon: Icons.call_end_rounded,
                        label: 'End',
                        backgroundColor: VoidColors.dark.destructive,
                        iconColor: Colors.white,
                        size: 54,
                        onTap: () => unawaited(
                          ref.read(callControllerProvider.notifier).endCall(),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideoCall(
    CallState state,
    CallPeer peer,
    Map<String, String>? authHeaders,
  ) {
    final notifier = ref.read(callControllerProvider.notifier);
    final remoteRenderer = notifier.remoteRenderer;
    final localRenderer = notifier.localRenderer;

    final showingLocalFull = _swapLocalRemote;
    final mainRenderer = showingLocalFull ? localRenderer : remoteRenderer;
    final mainHasVideo =
        showingLocalFull ? state.hasLocalVideo : state.hasRemoteVideo;
    final mainMirror = showingLocalFull ? state.isFrontCamera : false;

    final pipRenderer = showingLocalFull ? remoteRenderer : localRenderer;
    final pipHasVideo =
        showingLocalFull ? state.hasRemoteVideo : state.hasLocalVideo;
    final pipMirror = showingLocalFull ? false : state.isFrontCamera;

    return Material(
      color: Colors.black,
      child: GestureDetector(
        onTap: _toggleVideoChrome,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (mainRenderer != null && mainHasVideo)
              RTCVideoView(
                mainRenderer,
                mirror: mainMirror,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              )
            else
              Container(
                color: const Color(0xFF050505),
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VoidAvatar(
                      displayName: peer.displayName,
                      imageUrl: peer.avatarUrl,
                      httpHeaders: authHeaders,
                      size: 96,
                    ),
                    if (!_chromeVisible) ...[
                      const SizedBox(height: VoidSpacing.md),
                      Text(
                        peer.displayName,
                        style: VoidTypography.title.copyWith(color: Colors.white),
                      ),
                    ],
                    const SizedBox(height: VoidSpacing.md),
                    Text(
                      state.phase == CallPhase.outgoingRinging
                          ? (state.calleeOnline ? 'Ringing...' : 'Calling...')
                          : 'Connecting video...',
                      style: VoidTypography.meta.copyWith(
                        color: const Color(0xFF8E8E93),
                      ),
                    ),
                  ],
                ),
              ),
            if (pipRenderer != null && pipHasVideo)
              Positioned(
                right: _pipOffset.dx,
                top: _pipOffset.dy + MediaQuery.of(context).padding.top + 60,
                child: GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _swapLocalRemote = !_swapLocalRemote);
                  },
                  onPanUpdate: (details) {
                    setState(() {
                      _pipOffset = Offset(
                        (_pipOffset.dx - details.delta.dx).clamp(8.0, 260.0),
                        (_pipOffset.dy + details.delta.dy).clamp(8.0, 420.0),
                      );
                    });
                  },
                  child: Container(
                    width: 108,
                    height: 152,
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0x44FFFFFF),
                        width: 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RTCVideoView(
                          pipRenderer,
                          mirror: pipMirror,
                          objectFit:
                              RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                        ),
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: const BoxDecoration(
                              color: Color(0x99000000),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.swap_horiz_rounded,
                              size: 12,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            AnimatedOpacity(
              opacity: _chromeVisible ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 220),
              child: IgnorePointer(
                ignoring: !_chromeVisible,
                child: SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: VoidSpacing.lg,
                          vertical: VoidSpacing.md,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    showingLocalFull ? 'You' : peer.displayName,
                                    style: VoidTypography.title.copyWith(
                                      color: Colors.white,
                                    ),
                                  ),
                                Text(
                                  state.phase == CallPhase.connected
                                      ? '${ChatTimeFormat.formatDuration(state.elapsed)} · ${state.connectionRoute}'
                                      : state.phase == CallPhase.outgoingRinging
                                          ? (state.calleeOnline
                                              ? 'RINGING'
                                              : 'CALLING')
                                          : 'CONNECTING',
                                  style: VoidTypography.micro.copyWith(
                                    color: const Color(0xFFC7C7C7),
                                    letterSpacing: 0.6,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          VoidIconButton(
                            icon: Icons.cameraswitch_outlined,
                            bordered: true,
                            color: Colors.white,
                            backgroundColor: const Color(0xB3141414),
                            onPressed: () => unawaited(notifier.switchCamera()),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.only(bottom: VoidSpacing.xl),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: VoidSpacing.md,
                          vertical: VoidSpacing.sm + 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xD90E0E0E),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(color: const Color(0x33FFFFFF)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _CallRoundButton(
                              icon: state.isCameraOff
                                  ? Icons.videocam_off_rounded
                                  : Icons.videocam_rounded,
                              backgroundColor: state.isCameraOff
                                  ? const Color(0xFFF5F5F5)
                                  : const Color(0xFF1F1F1F),
                              iconColor: state.isCameraOff
                                  ? const Color(0xFF0A0A0A)
                                  : Colors.white,
                              size: 48,
                              onTap: () => unawaited(notifier.toggleCamera()),
                            ),
                            const SizedBox(width: VoidSpacing.md),
                            _CallRoundButton(
                              icon: state.isMuted
                                  ? Icons.mic_off_rounded
                                  : Icons.mic_rounded,
                              backgroundColor: state.isMuted
                                  ? const Color(0xFFF5F5F5)
                                  : const Color(0xFF1F1F1F),
                              iconColor: state.isMuted
                                  ? const Color(0xFF0A0A0A)
                                  : Colors.white,
                              size: 48,
                              onTap: () => unawaited(notifier.toggleMute()),
                            ),
                            const SizedBox(width: VoidSpacing.md),
                            _CallRoundButton(
                              icon: state.isSpeakerOn
                                  ? Icons.volume_up_rounded
                                  : Icons.volume_down_rounded,
                              backgroundColor: state.isSpeakerOn
                                  ? const Color(0xFFF5F5F5)
                                  : const Color(0xFF1F1F1F),
                              iconColor: state.isSpeakerOn
                                  ? const Color(0xFF0A0A0A)
                                  : Colors.white,
                              size: 48,
                              onTap: () => unawaited(notifier.toggleSpeaker()),
                            ),
                            const SizedBox(width: VoidSpacing.md),
                            _CallRoundButton(
                              icon: Icons.call_end_rounded,
                              backgroundColor: VoidColors.dark.destructive,
                              iconColor: Colors.white,
                              size: 48,
                              onTap: () => unawaited(notifier.endCall()),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Minimalist 5-bar kinetic acoustic signal (replaces generic pulsing rings).
class _AcousticBars extends StatelessWidget {
  const _AcousticBars({
    required this.progress,
    required this.active,
  });

  final double progress;
  final bool active;

  @override
  Widget build(BuildContext context) {
    const phases = <double>[0.0, 0.7, 1.4, 2.1, 2.8];
    return SizedBox(
      height: 22,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: phases.map((phase) {
          final wave = active
              ? 0.25 + 0.75 * (0.5 + 0.5 * math.sin((progress * 2 * math.pi) + phase))
              : 0.20;
          return Container(
            width: 3,
            height: 20 * wave,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: active ? const Color(0xFFE5E5E5) : const Color(0xFF4A4A4A),
              borderRadius: VoidRadii.pillAll,
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _CallRoundButton extends StatelessWidget {
  const _CallRoundButton({
    required this.icon,
    required this.backgroundColor,
    required this.iconColor,
    required this.size,
    required this.onTap,
    this.label,
  });

  final IconData icon;
  final Color backgroundColor;
  final Color iconColor;
  final double size;
  final VoidCallback onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size,
          child: Material(
            color: backgroundColor,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                HapticFeedback.mediumImpact();
                onTap();
              },
              child: Icon(icon, size: size * 0.42, color: iconColor),
            ),
          ),
        ),
        if (label != null) ...[
          const SizedBox(height: 8),
          Text(
            label!,
            style: VoidTypography.micro.copyWith(
              color: const Color(0xFFB3B3B3),
              fontSize: 11,
            ),
          ),
        ],
      ],
    );
  }
}
