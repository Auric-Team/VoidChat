import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/skydive/skydive_controller.dart';
import '../../core/skydive/skydive_protocol.dart';
import 'skydive_sheets.dart';
import 'widgets/void_bot_orb.dart';

/// VoidChat Skydive Command Studio — minimal OLED monochrome control surface
/// summoned from the Chats homescreen Bot Orb.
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _skydiveCtrl = ref.read(skydiveControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ctrl = _skydiveCtrl!;
      ctrl.setStudioForeground(true);
      await ctrl.refreshNativeStatus();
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
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      ctrl.setStudioForeground(false);
    }
  }

  Future<void> _submitPrompt() async {
    final text = _promptCtrl.text.trim();
    if (text.isEmpty) return;
    _promptCtrl.clear();
    HapticFeedback.lightImpact();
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

    final subtitle = state.isConnected
        ? '${state.brainLabel} · ${state.activeProvider ?? state.settings.engine.label}'
        : (state.connectionStatus == SkydiveConnectionStatus.connecting
            ? 'Connecting...'
            : 'Offline · ${state.settings.engine.label}');

    final needsAndroidAccessibility = state.nativeStatus.isAndroid &&
        !state.nativeStatus.accessibilityConnected;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Row(
          children: [
            VoidBotOrb(
              size: 28,
              isConnected: state.isConnected,
              isActive: state.isTaskActive,
              isListening: state.isRecordingVoice,
              needsAttention: state.pendingConfirm != null,
              onTap: () => unawaited(ctrl.connect()),
            ),
            const SizedBox(width: 8),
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
                      color: c.inkSecondary,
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
                  ? 'Hide floating orb over apps'
                  : 'Pin floating orb over apps',
              color: state.hudPinned ? c.online : c.inkSecondary,
              size: 36,
              iconSize: 19,
              onPressed: () => unawaited(ctrl.toggleHudPinned()),
            ),
          VoidIconButton(
            icon: Icons.terminal_rounded,
            tooltip: 'Protocol trace',
            size: 36,
            iconSize: 18,
            onPressed: _openTrace,
          ),
          VoidIconButton(
            icon: Icons.history_rounded,
            tooltip: 'History',
            size: 36,
            iconSize: 19,
            onPressed: _openHistory,
          ),
          VoidIconButton(
            icon: Icons.tune_rounded,
            tooltip: 'Skydive settings',
            size: 36,
            iconSize: 19,
            onPressed: _openSettings,
          ),
          const SizedBox(width: VoidSpacing.xs),
        ],
      ),
      body: Column(
        children: [
          // --- 3-Mode Segmented Control: Dry-Run | Guide | Drive ---
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.md,
              VoidSpacing.lg,
              VoidSpacing.sm,
            ),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.surface1,
                borderRadius: VoidRadii.mdAll,
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: SkydiveMode.values.map((m) {
                  final selected = state.settings.mode == m;
                  return Expanded(
                    child: InkWell(
                      borderRadius: VoidRadii.smAll,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(ctrl.setMode(m));
                      },
                      child: Container(
                        height: 34,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? c.surface3 : Colors.transparent,
                          borderRadius: VoidRadii.smAll,
                          border: selected
                              ? Border.all(color: c.borderStrong)
                              : null,
                        ),
                        child: Text(
                          m.label,
                          style: VoidTypography.meta.copyWith(
                            color: selected ? c.inkPrimary : c.inkSecondary,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
          ),

          // --- Connection Error Banner (if unreachable) ---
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
                      size: 16,
                      color: c.destructive,
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    Expanded(
                      child: Text(
                        state.lastError!,
                        maxLines: 3,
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

          // --- 2-Step Android 13+ Restricted Settings / Accessibility Onboarding ---
          if (needsAndroidAccessibility)
            _AndroidPhoneControlCard(
              supportsRestrictedHint:
                  state.nativeStatus.supportsRestrictedSettingsHint,
              onOpenAppDetails: () => unawaited(
                ref
                    .read(skydiveNativeBridgeProvider)
                    .openAppDetailsSettings(),
              ),
              onOpenAccessibility: () => unawaited(
                ref
                    .read(skydiveNativeBridgeProvider)
                    .openAccessibilitySettings(),
              ),
            )
          else if (!state.nativeStatus.isAndroid)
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
                  color: c.surface1,
                  borderRadius: VoidRadii.mdAll,
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      size: 15,
                      color: c.inkSecondary,
                    ),
                    const SizedBox(width: VoidSpacing.sm),
                    Expanded(
                      child: Text(
                        'In-app VoidChat control & remote Open Skydive Brain companion ready.',
                        style: VoidTypography.micro.copyWith(
                          color: c.inkSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // --- Interactive Safety Gate Confirmation Card ---
          if (state.pendingConfirm != null)
            _SafetyConfirmCard(
              confirm: state.pendingConfirm!,
              onDeny: () => unawaited(ctrl.replyToConfirm(false)),
              onApprove: () => unawaited(ctrl.replyToConfirm(true)),
            ),

          // --- Latest Answer Card with Copy + E2EE Share to Chat ---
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

          // --- Main Transcript / Step Timeline ---
          Expanded(
            child: state.timeline.isEmpty
                ? _SkydiveEmptyCanvas(
                    engine: state.settings.engine,
                    mode: state.settings.mode,
                    onPickPrompt: (p) {
                      _promptCtrl.text = p;
                      unawaited(_submitPrompt());
                    },
                    onOpenSettings: _openSettings,
                  )
                : ShaderMask(
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                      ],
                      stops: <double>[0.0, 0.04, 1.0],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: ListView.separated(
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
          ),

          // --- Bottom Composer Dock (Voice PTT + Prompt + Send / STOP) ---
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
                  VoidIconButton(
                    icon: state.isRecordingVoice
                        ? Icons.stop_rounded
                        : Icons.mic_none_rounded,
                    tooltip: state.isRecordingVoice
                        ? 'Finish voice command'
                        : 'Speak command',
                    bordered: true,
                    size: 42,
                    iconSize: 20,
                    color: state.isRecordingVoice
                        ? c.destructive
                        : c.inkPrimary,
                    backgroundColor: state.isRecordingVoice
                        ? c.destructiveSurface
                        : c.surface1,
                    onPressed: () {
                      HapticFeedback.mediumImpact();
                      if (state.isRecordingVoice) {
                        unawaited(ctrl.stopVoiceInput(sendEnd: true));
                      } else {
                        unawaited(ctrl.startVoiceInput());
                      }
                    },
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                  Expanded(
                    child: VoidTextField(
                      controller: _promptCtrl,
                      hint: state.isRecordingVoice
                          ? 'Listening...'
                          : 'Ask Skydive...',
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_submitPrompt()),
                      suffix: IconButton(
                        tooltip: 'Capture current screen',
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
                                      ? 'Screen captured & sent to Skydive'
                                      : 'Screen capture unavailable on this screen',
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
                      height: 42,
                      child: Material(
                        color: c.destructiveSurface,
                        shape: RoundedRectangleBorder(
                          borderRadius: VoidRadii.mdAll,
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
                                  Icons.stop_circle_outlined,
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
                      size: 42,
                      iconSize: 20,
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

class _AndroidPhoneControlCard extends StatelessWidget {
  const _AndroidPhoneControlCard({
    required this.supportsRestrictedHint,
    required this.onOpenAppDetails,
    required this.onOpenAccessibility,
  });

  final bool supportsRestrictedHint;
  final VoidCallback onOpenAppDetails;
  final VoidCallback onOpenAccessibility;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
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
          border: Border.all(color: c.borderStrong),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.accessibility_new_rounded,
                    size: 16, color: c.inkPrimary),
                const SizedBox(width: VoidSpacing.sm),
                Expanded(
                  child: Text(
                    'Enable full phone control',
                    style: VoidTypography.meta.copyWith(
                      color: c.inkPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              supportsRestrictedHint
                  ? '1. If sideloaded, open App Info → ⋮ → Allow restricted settings.\n2. Enable VoidChat Skydive Agent in Accessibility.'
                  : 'Enable VoidChat Skydive Agent in Accessibility to see and control any app on your phone.',
              style: VoidTypography.micro.copyWith(
                color: c.inkSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: VoidSpacing.sm + 2),
            Row(
              children: [
                if (supportsRestrictedHint) ...[
                  Expanded(
                    child: VoidButton(
                      label: '1. App Info',
                      variant: VoidButtonVariant.secondary,
                      compact: true,
                      onPressed: onOpenAppDetails,
                    ),
                  ),
                  const SizedBox(width: VoidSpacing.sm),
                ],
                Expanded(
                  child: VoidButton(
                    label: supportsRestrictedHint
                        ? '2. Accessibility'
                        : 'Enable Accessibility',
                    compact: true,
                    onPressed: onOpenAccessibility,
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
                minHeight: 3,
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
            borderRadius: BorderRadius.circular(VoidRadii.lg),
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
      'say' => (Icons.auto_awesome_outlined, c.inkPrimary),
      _ => (Icons.info_outline_rounded, c.inkSecondary),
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
            child: Icon(icon, size: 16, color: iconColor),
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
    required this.mode,
    required this.onPickPrompt,
    required this.onOpenSettings,
  });

  final SkydiveEngineKind engine;
  final SkydiveMode mode;
  final ValueChanged<String> onPickPrompt;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    const prompts = <String>[
      'Open Settings',
      'Show me a dry run',
      'Scroll down',
      'Send a test message (safety gate)',
    ];

    return ListView(
      padding: const EdgeInsets.symmetric(
        horizontal: VoidSpacing.xl,
        vertical: VoidSpacing.xl,
      ),
      children: [
        Center(
          child: VoidBotOrb(
            size: 68,
            isConnected: true,
            onTap: onOpenSettings,
          ),
        ),
        const SizedBox(height: VoidSpacing.lg),
        Text(
          'Say it. Your phone does it.',
          textAlign: TextAlign.center,
          style: VoidTypography.title.copyWith(color: c.inkPrimary),
        ),
        const SizedBox(height: VoidSpacing.xs + 2),
        Text(
          'Powered by Open Skydive · ${engine.label}\n'
          'Passwords & recovery keys are automatically masked. Press Volume Down anytime in Drive mode to stop.',
          textAlign: TextAlign.center,
          style: VoidTypography.micro.copyWith(
            color: c.inkSecondary,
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
        const SizedBox(height: VoidSpacing.xl),
        Center(
          child: VoidButton(
            label: 'Configure Brain or API Key',
            variant: VoidButtonVariant.secondary,
            icon: Icons.tune_rounded,
            expanded: false,
            compact: true,
            onPressed: onOpenSettings,
          ),
        ),
      ],
    );
  }
}
