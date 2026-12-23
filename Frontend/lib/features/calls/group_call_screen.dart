import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/calls/group_call_service.dart';
import '../../core/permissions/permission_service.dart';
import '../chats/chat_models.dart';
import 'add_to_call_sheet.dart';

/// Pure OLED monochrome mesh Group Voice & Video Call overlay.
class GroupCallScreen extends ConsumerWidget {
  const GroupCallScreen({super.key});

  Future<void> _join(
    BuildContext context,
    WidgetRef ref,
    GroupCallState state,
  ) async {
    final bool ok;
    if (state.isVideo) {
      ok = await VoidPermissionService.ensureCameraAndMic(context);
    } else {
      ok = await VoidPermissionService.ensureMicrophone(context);
    }
    if (!ok || state.callId == null || state.conversationId == null) return;
    await ref.read(groupCallControllerProvider.notifier).joinGroupCall(
          callId: state.callId!,
          conversationId: state.conversationId!,
          groupTitle: state.groupTitle,
          mediaType: state.mediaType,
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(groupCallControllerProvider);
    final notifier = ref.read(groupCallControllerProvider.notifier);
    final selfId = ref.watch(authStateProvider).session?.userId;
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    if (state.phase == GroupCallPhase.idle) return const SizedBox.shrink();

    final isRinging = state.phase == GroupCallPhase.ringing;
    final title = state.groupTitle.isEmpty ? 'Group call' : state.groupTitle;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.lg,
            vertical: VoidSpacing.xl,
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: VoidTypography.title.copyWith(
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isRinging
                              ? (state.isVideo
                                  ? 'INCOMING GROUP VIDEO CALL'
                                  : 'INCOMING GROUP VOICE CALL')
                              : (state.phase == GroupCallPhase.connected
                                  ? '${ChatTimeFormat.formatDuration(state.elapsed)} · ${state.participants.length} IN CALL'
                                  : state.phase == GroupCallPhase.ended
                                      ? 'CALL ENDED'
                                      : 'CONNECTING...'),
                          style: VoidTypography.micro.copyWith(
                            color: const Color(0xFF9E9E9E),
                            letterSpacing: 1.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (state.isVideo && !isRinging)
                    VoidIconButton(
                      icon: Icons.cameraswitch_outlined,
                      bordered: true,
                      color: Colors.white,
                      backgroundColor: const Color(0xFF141414),
                      onPressed: () => unawaited(notifier.switchCamera()),
                    ),
                ],
              ),
              const SizedBox(height: VoidSpacing.lg),
              Expanded(
                child: isRinging
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            VoidAvatar(
                              displayName: title,
                              size: 96,
                              isGroup: true,
                            ),
                            const SizedBox(height: VoidSpacing.lg),
                            Text(
                              state.startedBy != null
                                  ? '${state.startedBy!.displayName} started a call'
                                  : 'Active group call',
                              style: VoidTypography.body.copyWith(
                                color: const Color(0xFFB3B3B3),
                              ),
                            ),
                          ],
                        ),
                      )
                    : state.participants.isEmpty
                        ? const Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(Colors.white70),
                            ),
                          )
                        : GridView.builder(
                            itemCount: state.participants.length,
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: VoidSpacing.sm,
                              mainAxisSpacing: VoidSpacing.sm,
                              childAspectRatio: 0.85,
                            ),
                            itemBuilder: (_, index) {
                              final p = state.participants[index];
                              final isSelf = selfId != null && p.userId == selfId;
                              final renderer = isSelf
                                  ? notifier.localRenderer
                                  : notifier.remoteRendererFor(p.userId);
                              final hasVideo = state.isVideo &&
                                  (isSelf
                                      ? !state.isCameraOff
                                      : (state.remoteVideoActive[p.userId] ??
                                          false));
                              return Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFF101010),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: const Color(0xFF242424),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (renderer != null && hasVideo)
                                      RTCVideoView(
                                        renderer,
                                        mirror: isSelf && state.isFrontCamera,
                                        objectFit: RTCVideoViewObjectFit
                                            .RTCVideoViewObjectFitCover,
                                      )
                                    else
                                      Center(
                                        child: VoidAvatar(
                                          displayName: p.displayName,
                                          imageUrl: p.avatarUrl,
                                          httpHeaders: authHeaders,
                                          size: 56,
                                        ),
                                      ),
                                    Positioned(
                                      left: 10,
                                      bottom: 10,
                                      right: 10,
                                      child: Text(
                                        isSelf ? 'You' : p.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: VoidTypography.micro.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
              ),
              const SizedBox(height: VoidSpacing.lg),
              if (isRinging)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _GroupControlButton(
                      icon: Icons.call_end_rounded,
                      label: 'Dismiss',
                      bg: VoidColors.dark.destructive,
                      fg: Colors.white,
                      size: 62,
                      onTap: notifier.declineGroupRing,
                    ),
                    _GroupControlButton(
                      icon: state.isVideo
                          ? Icons.videocam_rounded
                          : Icons.call_rounded,
                      label: 'Join',
                      bg: const Color(0xFFF5F5F5),
                      fg: const Color(0xFF0A0A0A),
                      size: 62,
                      onTap: () => unawaited(_join(context, ref, state)),
                    ),
                  ],
                )
              else if (state.phase != GroupCallPhase.ended)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: VoidSpacing.md,
                    vertical: VoidSpacing.sm + 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E0E0E),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: const Color(0xFF242424)),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                      if (state.isVideo) ...[
                        _GroupControlButton(
                          icon: state.isCameraOff
                              ? Icons.videocam_off_rounded
                              : Icons.videocam_rounded,
                          bg: state.isCameraOff
                              ? const Color(0xFFF5F5F5)
                              : const Color(0xFF1F1F1F),
                          fg: state.isCameraOff
                              ? const Color(0xFF0A0A0A)
                              : Colors.white,
                          size: 48,
                          onTap: () => unawaited(notifier.toggleCamera()),
                        ),
                        const SizedBox(width: VoidSpacing.md),
                      ],
                      _GroupControlButton(
                        icon: state.isSpeakerOn
                            ? Icons.volume_up_rounded
                            : Icons.volume_down_rounded,
                        bg: state.isSpeakerOn
                            ? const Color(0xFFF5F5F5)
                            : const Color(0xFF1F1F1F),
                        fg: state.isSpeakerOn
                            ? const Color(0xFF0A0A0A)
                            : Colors.white,
                        size: 48,
                        onTap: () => unawaited(notifier.toggleSpeaker()),
                      ),
                      const SizedBox(width: VoidSpacing.md),
                      _GroupControlButton(
                        icon: state.isMuted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        bg: state.isMuted
                            ? const Color(0xFFF5F5F5)
                            : const Color(0xFF1F1F1F),
                        fg: state.isMuted
                            ? const Color(0xFF0A0A0A)
                            : Colors.white,
                        size: 48,
                        onTap: () => unawaited(notifier.toggleMute()),
                      ),
                      const SizedBox(width: VoidSpacing.sm + 2),
                      _GroupControlButton(
                        icon: Icons.person_add_alt_1_outlined,
                        bg: const Color(0xFF1F1F1F),
                        fg: Colors.white,
                        size: 46,
                        onTap: () {
                          final exclude = <String>{
                            ?selfId,
                            for (final p in state.participants) p.userId,
                          };
                          unawaited(
                            showAddToCallSheet(
                              context,
                              excludeUserIds: exclude,
                              onInvite: (userId, _) =>
                                  notifier.inviteParticipant(userId),
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: VoidSpacing.sm + 2),
                      _GroupControlButton(
                        icon: Icons.call_end_rounded,
                        bg: VoidColors.dark.destructive,
                        fg: Colors.white,
                        size: 46,
                        onTap: () => unawaited(notifier.leaveGroupCall()),
                      ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupControlButton extends StatelessWidget {
  const _GroupControlButton({
    required this.icon,
    required this.bg,
    required this.fg,
    required this.size,
    required this.onTap,
    this.label,
  });

  final IconData icon;
  final Color bg;
  final Color fg;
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
            color: bg,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                HapticFeedback.mediumImpact();
                onTap();
              },
              child: Icon(icon, size: size * 0.42, color: fg),
            ),
          ),
        ),
        if (label != null) ...[
          const SizedBox(height: 6),
          Text(
            label!,
            style: VoidTypography.micro.copyWith(color: const Color(0xFFB3B3B3)),
          ),
        ],
      ],
    );
  }
}
