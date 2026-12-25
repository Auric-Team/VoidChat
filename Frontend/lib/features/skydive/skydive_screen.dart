import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/skydive/skydive_controller.dart';
import '../../core/skydive/skydive_protocol.dart';
import 'skydive_sheets.dart';
import 'widgets/void_bot_orb.dart';

/// Pure OLED monochrome VoidChat Skydive agent command console.
class SkydiveScreen extends ConsumerStatefulWidget {
  const SkydiveScreen({
    super.key,
    this.autoVoice = false,
  });

  final bool autoVoice;

  @override
  ConsumerState<SkydiveScreen> createState() => _SkydiveScreenState();
}

class _SkydiveScreenState extends ConsumerState<SkydiveScreen>
    with WidgetsBindingObserver {
  final _promptCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  SkydiveController? _skydiveCtrl;

  bool _micGranted = false;
  bool _overlayGranted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _skydiveCtrl = ref.read(skydiveControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ctrl = _skydiveCtrl!;
      ctrl.setStudioForeground(true);
      await Future.wait(<Future<void>>[
        ctrl.refreshNativeStatus(),
        _refreshLocalPermissions(),
      ]);
      if (!mounted) return;
      final current = ref.read(skydiveControllerProvider);
      if (!current.isConnected) {
        await ctrl.connect();
      }
      if (widget.autoVoice && mounted) {
        await ctrl.startVoiceInput();
      }
    });
  }

  @override
  void dispose() {
    _skydiveCtrl?.setStudioForeground(false);
    WidgetsBinding.instance.removeObserver(this);
    _promptCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final ctrl = ref.read(skydiveControllerProvider.notifier);
    if (state == AppLifecycleState.resumed) {
      ctrl.setStudioForeground(true);
      unawaited(ctrl.refreshNativeStatus());
      unawaited(_refreshLocalPermissions());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      ctrl.setStudioForeground(false);
    }
  }

  Future<void> _refreshLocalPermissions() async {
    try {
      final mic = await Permission.microphone.status;
      final overlay = await Permission.systemAlertWindow.status;
      if (!mounted) return;
      setState(() {
        _micGranted = mic.isGranted || mic.isLimited;
        _overlayGranted = overlay.isGranted;
      });
    } catch (_) {
      // Desktop / test environments without permission channel.
    }
  }

  Future<void> _submitPrompt() async {
    final text = _promptCtrl.text.trim();
    if (text.isEmpty) return;
    _promptCtrl.clear();
    HapticFeedback.selectionClick();
    await ref.read(skydiveControllerProvider.notifier).sendPrompt(text);
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const SkydiveSettingsSheet(),
    );
  }

  void _openHistory() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const SkydiveHistorySheet(),
    );
  }

  void _openTrace() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const SkydiveTraceSheet(),
    );
  }

  void _shareAnswer(String answer) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SkydiveShareToChatSheet(text: answer),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final state = ref.watch(skydiveControllerProvider);
    final ctrl = ref.read(skydiveControllerProvider.notifier);

    final statusDotColor = switch (state.connectionStatus) {
      SkydiveConnectionStatus.connected => c.online,
      SkydiveConnectionStatus.error => c.destructive,
      _ => c.inkMuted,
    };

    final relayMode = state.relayInfo?.mode ?? state.relayInfo?.provider;
    final subtitle = state.isConnected
        ? '${state.brainLabel} · ${relayMode ?? state.activeProvider ?? state.settings.engine.label}'
        : (state.connectionStatus == SkydiveConnectionStatus.connecting
            ? 'Connecting...'
            : (relayMode != null
                ? 'Offline · $relayMode'
                : 'Offline · ${state.settings.engine.label}'));

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Row(
          children: [
            VoidBotOrb(
              size: 30,
              isConnected: state.isConnected,
              isActive: state.isTaskActive,
              isListening: state.isRecordingVoice,
              needsAttention: state.pendingConfirm != null,
              onTap: () => unawaited(ctrl.connect()),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        'Skydive',
                        style: VoidTypography.title.copyWith(
                          color: c.inkPrimary,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: statusDotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VoidTypography.micro.copyWith(
                      color: c.inkMuted,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (state.nativeStatus.isAndroid)
            VoidIconButton(
              icon: state.hudPinned
                  ? Icons.picture_in_picture_alt_rounded
                  : Icons.picture_in_picture_alt_outlined,
              tooltip: state.hudPinned
                  ? 'Hide overlay bar'
                  : 'Pin overlay bar',
              color: state.hudPinned ? c.online : c.inkSecondary,
              size: 36,
              iconSize: 18,
              onPressed: () => unawaited(ctrl.toggleHudPinned()),
            ),
          VoidIconButton(
            icon: Icons.terminal_rounded,
            tooltip: 'Trace',
            size: 36,
            iconSize: 18,
            onPressed: _openTrace,
          ),
          VoidIconButton(
            icon: Icons.history_rounded,
            tooltip: 'History',
            size: 36,
            iconSize: 18,
            onPressed: _openHistory,
          ),
          VoidIconButton(
            icon: Icons.tune_rounded,
            tooltip: 'Settings',
            size: 36,
            iconSize: 18,
            onPressed: _openSettings,
          ),
          const SizedBox(width: VoidSpacing.xs),
        ],
      ),
      body: Column(
        children: [
          // 3-Mode monochrome segmented switcher: Dry-Run | Guide | Drive
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.sm + 2,
              VoidSpacing.lg,
              VoidSpacing.sm,
            ),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: c.surface1,
                borderRadius: VoidRadii.pillAll,
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: SkydiveMode.values.map((m) {
                  final selected = state.settings.mode == m;
                  return Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(ctrl.setMode(m));
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? c.accent : Colors.transparent,
                          borderRadius: VoidRadii.pillAll,
                        ),
                        child: Text(
                          m.label,
                          style: VoidTypography.micro.copyWith(
                            color: selected ? c.accentInk : c.inkSecondary,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
          ),

          // Compact one-tap permission readiness strip (Android only)
          if (state.nativeStatus.isAndroid)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                0,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Wrap(
                spacing: VoidSpacing.xs + 2,
                runSpacing: VoidSpacing.xs,
                children: [
                  _ReadinessPill(
                    label: 'Accessibility',
                    granted: state.nativeStatus.accessibilityConnected,
                    onTap: () => unawaited(
                      ref
                          .read(skydiveNativeBridgeProvider)
                          .openAccessibilitySettings(),
                    ),
                  ),
                  _ReadinessPill(
                    label: 'Overlay',
                    granted: state.nativeStatus.accessibilityConnected ||
                        _overlayGranted,
                    onTap: () async {
                      await Permission.systemAlertWindow.request();
                      await _refreshLocalPermissions();
                    },
                  ),
                  _ReadinessPill(
                    label: 'Mic',
                    granted: _micGranted,
                    onTap: () async {
                      final ok =
                          await VoidPermissionService.ensureMicrophone(context);
                      if (mounted) setState(() => _micGranted = ok);
                    },
                  ),
                  if (state.nativeStatus.supportsRestrictedSettingsHint &&
                      !state.nativeStatus.accessibilityConnected)
                    _ReadinessPill(
                      label: 'App Info',
                      granted: false,
                      isActionOnly: true,
                      onTap: () => unawaited(
                        ref
                            .read(skydiveNativeBridgeProvider)
                            .openAppDetailsSettings(),
                      ),
                    ),
                ],
              ),
            ),

          // Connection error strip
          if (state.lastError != null && state.lastError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                0,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: VoidSpacing.md,
                  vertical: VoidSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: c.destructiveSurface,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(
                    color: c.destructive.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 15,
                      color: c.destructive,
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    Expanded(
                      child: Text(
                        state.lastError!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: VoidTypography.micro.copyWith(
                          color: c.inkPrimary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => unawaited(ctrl.connect()),
                      child: Text(
                        'Retry',
                        style: VoidTypography.micro.copyWith(
                          color: c.inkPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Interactive Safety Gate Confirmation Card
          if (state.pendingConfirm != null)
            _SafetyConfirmCard(
              confirm: state.pendingConfirm!,
              onDeny: () => unawaited(ctrl.replyToConfirm(false)),
              onApprove: () => unawaited(ctrl.replyToConfirm(true)),
            ),

          // Latest Answer Card
          if (state.latestAnswer != null && state.latestAnswer!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                0,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Container(
                padding: const EdgeInsets.all(VoidSpacing.md),
                decoration: BoxDecoration(
                  color: c.surface1,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.borderStrong),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'ANSWER',
                          style: VoidTypography.micro.copyWith(
                            color: c.inkMuted,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.7,
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: () {
                            Clipboard.setData(
                              ClipboardData(text: state.latestAnswer!),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Answer copied')),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Text(
                              'Copy',
                              style: VoidTypography.micro.copyWith(
                                color: c.inkSecondary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => _shareAnswer(state.latestAnswer!),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: c.surface2,
                              borderRadius: VoidRadii.pillAll,
                              border: Border.all(color: c.borderStrong),
                            ),
                            child: Text(
                              'Share to chat',
                              style: VoidTypography.micro.copyWith(
                                color: c.inkPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: VoidSpacing.xs + 2),
                    Text(
                      state.latestAnswer!,
                      style: VoidTypography.body.copyWith(
                        color: c.inkPrimary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          const VoidDivider(),

          // Step-by-step action log (pure flat surface, zero gradients)
          Expanded(
            child: state.timeline.isEmpty
                ? _SkydiveEmptyCanvas(
                    engine: state.settings.engine,
                    isConnected: state.isConnected,
                    onPickPrompt: (p) {
                      _promptCtrl.text = p;
                      unawaited(_submitPrompt());
                    },
                    onOpenSettings: _openSettings,
                  )
                : ListView.separated(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.lg,
                      VoidSpacing.md,
                      VoidSpacing.lg,
                      VoidSpacing.lg,
                    ),
                    itemCount: state.timeline.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: VoidSpacing.sm),
                    itemBuilder: (_, idx) =>
                        _TimelineRow(entry: state.timeline[idx]),
                  ),
          ),

          // Bottom command dock
          const VoidDivider(),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.md,
                VoidSpacing.sm,
                VoidSpacing.md,
                VoidSpacing.sm,
              ),
              child: Row(
                children: [
                  Material(
                    color: state.isRecordingVoice
                        ? c.destructiveSurface
                        : c.surface2,
                    shape: CircleBorder(
                      side: BorderSide(
                        color: state.isRecordingVoice
                            ? c.destructive
                            : c.borderStrong,
                        width: 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () {
                        HapticFeedback.mediumImpact();
                        if (state.isRecordingVoice) {
                          unawaited(ctrl.stopVoiceInput(sendEnd: true));
                        } else {
                          unawaited(ctrl.startVoiceInput());
                        }
                      },
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(
                          state.isRecordingVoice
                              ? Icons.stop_rounded
                              : Icons.mic_none_rounded,
                          size: 19,
                          color: state.isRecordingVoice
                              ? c.destructive
                              : c.inkPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  Expanded(
                    child: VoidTextField(
                      controller: _promptCtrl,
                      hint: state.isRecordingVoice
                          ? 'Listening...'
                          : 'Command Skydive...',
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_submitPrompt()),
                      suffix: IconButton(
                        tooltip: 'Capture screen',
                        icon: Icon(
                          Icons.screenshot_outlined,
                          size: 18,
                          color: c.inkSecondary,
                        ),
                        onPressed: () async {
                          HapticFeedback.selectionClick();
                          final ok = await ctrl.captureAndSendFrame();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  ok
                                      ? 'Screen captured'
                                      : 'Screen capture unavailable',
                                ),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  if (state.isTaskActive)
                    SizedBox(
                      height: 40,
                      child: Material(
                        color: c.destructiveSurface,
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: c.destructive.withValues(alpha: 0.65),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            HapticFeedback.heavyImpact();
                            unawaited(ctrl.emergencyStop(source: 'stop_button'));
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.stop_rounded,
                                  size: 16,
                                  color: c.destructive,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'STOP',
                                  style: VoidTypography.micro.copyWith(
                                    color: c.destructive,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    VoidIconButton(
                      icon: Icons.arrow_upward_rounded,
                      tooltip: 'Send command',
                      size: 40,
                      iconSize: 19,
                      color: c.accentInk,
                      backgroundColor: c.accent,
                      onPressed: () => unawaited(_submitPrompt()),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReadinessPill extends StatelessWidget {
  const _ReadinessPill({
    required this.label,
    required this.granted,
    required this.onTap,
    this.isActionOnly = false,
  });

  final String label;
  final bool granted;
  final VoidCallback onTap;
  final bool isActionOnly;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return InkWell(
      borderRadius: VoidRadii.pillAll,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: VoidRadii.pillAll,
          border: Border.all(
            color: granted ? c.border : c.borderStrong,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isActionOnly) ...[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: granted ? c.online : c.inkMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
            ] else ...[
              Icon(Icons.settings_outlined, size: 12, color: c.inkSecondary),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: VoidTypography.micro.copyWith(
                color: granted ? c.inkSecondary : c.inkPrimary,
                fontSize: 11,
                fontWeight: granted ? FontWeight.w500 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SafetyConfirmCard extends StatelessWidget {
  const _SafetyConfirmCard({
    required this.confirm,
    required this.onDeny,
    required this.onApprove,
  });

  final SkydivePendingConfirm confirm;
  final VoidCallback onDeny;
  final VoidCallback onApprove;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final progress = confirm.totalSeconds > 0
        ? (confirm.remainingSeconds / confirm.totalSeconds).clamp(0.0, 1.0)
        : 0.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        VoidSpacing.lg,
        0,
        VoidSpacing.lg,
        VoidSpacing.sm,
      ),
      child: Container(
        padding: const EdgeInsets.all(VoidSpacing.md),
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: VoidRadii.mdAll,
          border: Border.all(color: c.destructive.withValues(alpha: 0.65)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.gpp_maybe_outlined, size: 16, color: c.destructive),
                const SizedBox(width: 6),
                Text(
                  'SAFETY CONFIRMATION',
                  style: VoidTypography.micro.copyWith(
                    color: c.destructive,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
                const Spacer(),
                Text(
                  '${confirm.remainingSeconds}s',
                  style: VoidTypography.mono.copyWith(
                    color: c.inkSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: VoidSpacing.xs + 2),
            Text(
              confirm.summary,
              style: VoidTypography.body.copyWith(
                color: c.inkPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (confirm.reason != null && confirm.reason!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                confirm.reason!,
                style: VoidTypography.micro.copyWith(color: c.inkSecondary),
              ),
            ],
            const SizedBox(height: VoidSpacing.sm),
            ClipRRect(
              borderRadius: VoidRadii.pillAll,
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 2.5,
                backgroundColor: c.surface3,
                valueColor: AlwaysStoppedAnimation<Color>(c.destructive),
              ),
            ),
            const SizedBox(height: VoidSpacing.md),
            Row(
              children: [
                Expanded(
                  child: VoidButton(
                    label: 'Deny',
                    variant: VoidButtonVariant.destructive,
                    compact: true,
                    onPressed: onDeny,
                  ),
                ),
                const SizedBox(width: VoidSpacing.sm),
                Expanded(
                  child: VoidButton(
                    label: 'Approve',
                    compact: true,
                    onPressed: onApprove,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.entry});
  final SkydiveTimelineEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);

    if (entry.kind == 'user') {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.80,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.md,
            vertical: VoidSpacing.sm + 2,
          ),
          decoration: BoxDecoration(
            color: c.bubbleOutgoing,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            entry.title,
            style: VoidTypography.body.copyWith(
              color: c.bubbleOutgoingInk,
              fontSize: 14,
            ),
          ),
        ),
      );
    }

    final (IconData icon, Color iconColor) = switch (entry.kind) {
      'command' => (
          entry.ok == false
              ? Icons.close_rounded
              : Icons.check_circle_outline_rounded,
          entry.ok == false ? c.destructive : c.online,
        ),
      'safety' => (
          Icons.shield_outlined,
          entry.outcome == 'block'
              ? c.destructive
              : (entry.outcome == 'confirm' ? c.inkPrimary : c.online),
        ),
      'error' => (Icons.error_outline_rounded, c.destructive),
      'say' => (Icons.chat_bubble_outline_rounded, c.inkPrimary),
      _ => (Icons.terminal_rounded, c.inkSecondary),
    };

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: VoidSpacing.md,
        vertical: VoidSpacing.sm + 2,
      ),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: VoidRadii.mdAll,
        border: Border.all(color: c.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 15, color: iconColor),
          ),
          const SizedBox(width: VoidSpacing.sm + 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.title,
                  style: (entry.kind == 'command'
                          ? VoidTypography.mono
                          : VoidTypography.body)
                      .copyWith(
                    color: c.inkPrimary,
                    fontSize: entry.kind == 'command' ? 12.5 : 14,
                  ),
                ),
                if (entry.detail != null && entry.detail!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    entry.detail!,
                    style: VoidTypography.micro.copyWith(color: c.inkSecondary),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SkydiveEmptyCanvas extends StatelessWidget {
  const _SkydiveEmptyCanvas({
    required this.engine,
    required this.isConnected,
    required this.onPickPrompt,
    required this.onOpenSettings,
  });

  final SkydiveEngineKind engine;
  final bool isConnected;
  final ValueChanged<String> onPickPrompt;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    const prompts = <String>[
      'Open Chrome',
      'Open Settings',
      'Scroll down',
      'Send a test message (safety gate)',
    ];

    return ListView(
      padding: const EdgeInsets.symmetric(
        horizontal: VoidSpacing.xl,
        vertical: VoidSpacing.xxl,
      ),
      children: [
        Center(
          child: VoidBotOrb(
            size: 52,
            isConnected: isConnected,
            onTap: onOpenSettings,
          ),
        ),
        const SizedBox(height: VoidSpacing.lg),
        Text(
          'Command console',
          textAlign: TextAlign.center,
          style: VoidTypography.title.copyWith(color: c.inkPrimary),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        Text(
          '${engine.label} · Passwords masked · Volume Down stops Drive mode',
          textAlign: TextAlign.center,
          style: VoidTypography.micro.copyWith(
            color: c.inkMuted,
            height: 1.45,
          ),
        ),
        const SizedBox(height: VoidSpacing.xl),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: VoidSpacing.sm,
          runSpacing: VoidSpacing.sm,
          children: prompts.map((p) {
            return InkWell(
              borderRadius: VoidRadii.pillAll,
              onTap: () => onPickPrompt(p),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: VoidSpacing.md,
                  vertical: VoidSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: c.surface1,
                  borderRadius: VoidRadii.pillAll,
                  border: Border.all(color: c.borderStrong),
                ),
                child: Text(
                  p,
                  style: VoidTypography.meta.copyWith(
                    color: c.inkPrimary,
                    fontSize: 12.5,
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ],
    );
  }
}
