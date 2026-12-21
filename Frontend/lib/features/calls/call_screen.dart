import 'dart:async';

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

/// Full-screen OLED monochrome Ultra-HD Voice & Video Call overlay.
class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({super.key});

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  )..repeat();

  bool _chromeVisible = true;
  Offset _pipOffset = const Offset(16, 16);
  Timer? _hideChromeTimer;

  @override
  void dispose() {
    _hideChromeTimer?.cancel();
    _pulseController.dispose();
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
        state.isVideo ? 'INCOMING VIDEO CALL' : 'INCOMING VOICE CALL',
      CallPhase.outgoingRinging =>
        state.calleeOnline ? 'RINGING' : 'CALLING',
      CallPhase.connecting => 'CONNECTING',
      CallPhase.connected => ChatTimeFormat.formatDuration(state.elapsed),
      CallPhase.ended => (state.endReason ?? 'CALL ENDED').toUpperCase(),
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
              Text(
                statusLabel,
                style: VoidTypography.micro.copyWith(
                  color: const Color(0xFF9E9E9E),
                  letterSpacing: 1.8,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              const SizedBox(height: VoidSpacing.sm),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF101010),
                  borderRadius: VoidRadii.pillAll,
                  border: Border.all(color: const Color(0xFF262626)),
                ),
                child: Text(
                  state.phase == CallPhase.connected
                      ? state.connectionRoute
                      : 'E2EE · DTLS-SRTP',
                  style: VoidTypography.micro.copyWith(
                    color: const Color(0xFFC7C7C7),
                    fontSize: 10,
                    letterSpacing: 0.9,
                  ),
                ),
              ),
              const Spacer(),
              SizedBox(
                width: 220,
                height: 220,
                child: AnimatedBuilder(
                  animation: _pulseController,
                  builder: (_, _) {
                    final t = _pulseController.value;
                    final pulseActive = state.phase != CallPhase.ended;
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        if (pulseActive) ...[
                          _AcousticRing(
                            size: 136 + (t * 72),
                            opacity: (1.0 - t) * 0.28,
                          ),
                          _AcousticRing(
                            size: 136 + (((t + 0.5) % 1.0) * 72),
                            opacity: (1.0 - ((t + 0.5) % 1.0)) * 0.22,
                          ),
                        ],
                        Container(
                          width: 126,
                          height: 126,
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFF333333),
                              width: 1,
                            ),
                          ),
                          child: VoidAvatar(
                            displayName: peer.displayName,
                            imageUrl: peer.avatarUrl,
                            httpHeaders: authHeaders,
                            size: 118,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: VoidSpacing.xl),
              Text(
                peer.displayName,
                style: VoidTypography.display.copyWith(
                  color: const Color(0xFFF5F5F5),
                  fontSize: 28,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                '@${peer.username}',
                style: VoidTypography.meta.copyWith(
                  color: const Color(0xFF8E8E93),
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
                      size: 68,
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
                      size: 68,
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
                    color: const Color(0xFF0F0F0F),
                    borderRadius: BorderRadius.circular(28),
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
                            : const Color(0xFF1D1D1D),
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
                            : const Color(0xFF1D1D1D),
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

    return Material(
      color: Colors.black,
      child: GestureDetector(
        onTap: _toggleVideoChrome,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (remoteRenderer != null && state.hasRemoteVideo)
              RTCVideoView(
                remoteRenderer,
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
                    const SizedBox(height: VoidSpacing.md),
                    Text(
                      peer.displayName,
                      style: VoidTypography.title.copyWith(color: Colors.white),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      state.phase == CallPhase.outgoingRinging
                          ? 'Calling...'
                          : 'Connecting video...',
                      style: VoidTypography.meta.copyWith(
                        color: const Color(0xFF8E8E93),
                      ),
                    ),
                  ],
                ),
              ),
            if (localRenderer != null && state.hasLocalVideo)
              Positioned(
                right: _pipOffset.dx,
                top: _pipOffset.dy + MediaQuery.of(context).padding.top + 60,
                child: GestureDetector(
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
                    child: RTCVideoView(
                      localRenderer,
                      mirror: state.isFrontCamera,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                ),
              ),
            AnimatedOpacity(
              opacity: _chromeVisible ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 220),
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
                                  peer.displayName,
                                  style: VoidTypography.title.copyWith(
                                    color: Colors.white,
                                  ),
                                ),
                                Text(
                                  state.phase == CallPhase.connected
                                      ? '${ChatTimeFormat.formatDuration(state.elapsed)} · ${state.connectionRoute}'
                                      : state.phase == CallPhase.outgoingRinging
                                          ? 'RINGING'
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
          ],
        ),
      ),
    );
  }
}

class _AcousticRing extends StatelessWidget {
  const _AcousticRing({required this.size, required this.opacity});

  final double size;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: opacity.clamp(0.0, 1.0)),
          width: 1,
        ),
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
