import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/skydive/skydive_controller.dart';
import 'skydive_sheets.dart';
import 'widgets/void_bot_orb.dart';

/// Minimal OLED monochrome chat interface for Void Agent (Skydive).
///
/// Mirrors `ChatThreadScreen` craft: calm AppBar, single Settings icon,
/// normal chat bubbles, collapsible inline steps pill, and clean composer.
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
  final _focusNode = FocusNode();
  final _scrollCtrl = ScrollController();
  final Set<String> _expandedStepEntryIds = <String>{};
  SkydiveController? _skydiveCtrl;
  bool _hasText = false;
  bool _nativeStatusChecked = false;

  void _dismissKeyboard({bool onlyIfFocused = false}) {
    if (onlyIfFocused) {
      if (!mounted || !_focusNode.hasFocus) return;
      if (ModalRoute.of(context)?.isCurrent == false) return;
    }
    _focusNode.unfocus();
    if (!onlyIfFocused) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide').catchError(
      (_) {},
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _promptCtrl.addListener(_handleTextChange);
    _skydiveCtrl = ref.read(skydiveControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ctrl = _skydiveCtrl!;
      ctrl.setStudioForeground(true);
      await ctrl.refreshNativeStatus();
      if (!mounted) return;
      setState(() => _nativeStatusChecked = true);
      final current = ref.read(skydiveControllerProvider);
      if (!current.isConnected) {
        await ctrl.connect();
      }
      if (widget.autoVoice && mounted) {
        await _toggleLiveVoice(ctrl, ref.read(skydiveControllerProvider));
      }
    });
  }

  void _handleTextChange() {
    final next = _promptCtrl.text.trim().isNotEmpty;
    if (next != _hasText && mounted) {
      setState(() => _hasText = next);
    }
  }

  @override
  void dispose() {
    _skydiveCtrl?.setStudioForeground(false);
    WidgetsBinding.instance.removeObserver(this);
    _promptCtrl.removeListener(_handleTextChange);
    _promptCtrl.dispose();
    _focusNode.dispose();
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

  Future<void> _submitPrompt([String? preset]) async {
    final text = (preset ?? _promptCtrl.text).trim();
    if (text.isEmpty) return;
    _promptCtrl.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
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
    _dismissKeyboard();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const SkydiveSettingsSheet(),
    );
  }

  void _showBubbleActions(String text) {
    if (text.trim().isEmpty) return;
    HapticFeedback.mediumImpact();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        final c = VoidColors.of(ctx);
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: VoidSpacing.sm),
              ListTile(
                leading: Icon(Icons.copy_rounded, size: 20, color: c.inkPrimary),
                title: Text(
                  'Copy',
                  style: VoidTypography.body.copyWith(color: c.inkPrimary),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Clipboard.setData(ClipboardData(text: text));
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Copied')),
                    );
                  }
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.ios_share_rounded,
                  size: 20,
                  color: c.inkPrimary,
                ),
                title: Text(
                  'Share to chat',
                  style: VoidTypography.body.copyWith(color: c.inkPrimary),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => SkydiveShareToChatSheet(text: text),
                  );
                },
              ),
              const SizedBox(height: VoidSpacing.sm),
            ],
          ),
        );
      },
    );
  }

  void _toggleStepsExpanded(String entryId) {
    setState(() {
      if (_expandedStepEntryIds.contains(entryId)) {
        _expandedStepEntryIds.remove(entryId);
      } else {
        _expandedStepEntryIds.add(entryId);
      }
    });
  }

  Future<void> _toggleLiveVoice(
    SkydiveController ctrl,
    SkydiveState state,
  ) async {
    _dismissKeyboard();
    HapticFeedback.mediumImpact();
    if (!state.isLiveVoiceActive) {
      final ok = await VoidPermissionService.ensureMicrophone(context);
      if (!ok || !mounted) return;
    }
    await ctrl.toggleLiveVoice();
  }

  String _voicePhaseLabel(SkydiveState state) {
    if (state.isVoiceMuted || state.voicePhase == SkydiveVoicePhase.muted) {
      return 'Muted';
    }
    if (state.isVoicePlaying ||
        state.voicePhase == SkydiveVoicePhase.speaking) {
      return 'Speaking...';
    }
    return 'Listening...';
  }

  String _subtitleFor(SkydiveState state) {
    if (state.isLiveVoiceActive) return _voicePhaseLabel(state);
    if (state.isRecordingVoice) return 'Listening...';
    if (state.pendingConfirm != null) return 'Waiting for approval';
    if (state.isTaskActive) {
      return state.brainLabel == 'Working' ? 'Working...' : 'Thinking...';
    }
    return switch (state.connectionStatus) {
      SkydiveConnectionStatus.connected => 'Ready',
      SkydiveConnectionStatus.connecting => 'Connecting...',
      SkydiveConnectionStatus.disconnected => 'Offline',
      SkydiveConnectionStatus.error => 'Offline',
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final state = ref.watch(skydiveControllerProvider);
    final ctrl = ref.read(skydiveControllerProvider.notifier);

    ref.listen<int>(
      skydiveControllerProvider.select((s) => s.timeline.length),
      (prev, next) {
        if (prev != null && next > prev) {
          _scrollToBottom();
        }
      },
    );
    ref.listen<bool>(
      skydiveControllerProvider.select((s) => s.pendingConfirm != null),
      (prev, next) {
        if (next && prev != true) {
          _scrollToBottom();
        }
      },
    );

    final needsAccessibility = _nativeStatusChecked &&
        state.nativeStatus.isAndroid &&
        !state.nativeStatus.accessibilityConnected;
    final visibleEntries = state.timeline
        .where((e) => !(e.kind == 'safety' && e.outcome == 'allow'))
        .toList(growable: false);
    final lastEntry = visibleEntries.isNotEmpty ? visibleEntries.last : null;
    final showPendingBubble = state.isTaskActive &&
        (lastEntry == null || lastEntry.kind == 'user');
    final showEmptyState =
        visibleEntries.isEmpty && !state.isTaskActive && state.pendingConfirm == null;

    final itemCount = visibleEntries.length +
        (showPendingBubble ? 1 : 0) +
        (state.pendingConfirm != null ? 1 : 0);

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        _dismissKeyboard();
      },
      child: Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Row(
          children: [
            VoidBotOrb(
              size: 34,
              showStatusDot: false,
              isConnected: state.isConnected,
              isActive: state.isTaskActive,
              isListening: state.isRecordingVoice,
              needsAttention: state.pendingConfirm != null,
              tooltip: 'Void Agent',
              onTap: () => unawaited(ctrl.connect()),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Void Agent',
                    style: VoidTypography.title.copyWith(
                      color: c.inkPrimary,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    _subtitleFor(state),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VoidTypography.micro.copyWith(
                      color: c.inkSecondary,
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
          VoidIconButton(
            icon: Icons.tune_rounded,
            tooltip: 'Settings',
            size: 36,
            iconSize: 19,
            onPressed: _openSettings,
          ),
          const SizedBox(width: VoidSpacing.xs),
        ],
      ),
      body: Column(
        children: [
          if (needsAccessibility)
            Material(
              color: c.surface1,
              child: InkWell(
                onTap: () => unawaited(
                  ref
                      .read(skydiveNativeBridgeProvider)
                      .openAccessibilitySettings(),
                ),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: VoidSpacing.lg,
                    vertical: VoidSpacing.sm + 1,
                  ),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Enable Accessibility to control apps',
                          style: VoidTypography.micro.copyWith(
                            color: c.inkPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 16,
                        color: c.inkSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),

          if (state.lastError != null && state.lastError!.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: VoidSpacing.lg,
                vertical: VoidSpacing.xs + 2,
              ),
              decoration: BoxDecoration(
                color: c.destructiveSurface,
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      state.lastError!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: VoidTypography.micro.copyWith(color: c.inkPrimary),
                    ),
                  ),
                  TextButton(
                    onPressed: () => unawaited(ctrl.connect()),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 30),
                    ),
                    child: Text(
                      'Retry',
                      style: VoidTypography.micro.copyWith(
                        color: c.inkPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          Expanded(
            child: showEmptyState
                ? _EmptyChatState(
                    isConnected: state.isConnected,
                    onPickPrompt: (prompt) => unawaited(_submitPrompt(prompt)),
                    onTapMark: _openSettings,
                  )
                : ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.fromLTRB(
                      VoidSpacing.md,
                      VoidSpacing.md,
                      VoidSpacing.md,
                      VoidSpacing.md,
                    ),
                    itemCount: itemCount,
                    itemBuilder: (_, idx) {
                      if (idx < visibleEntries.length) {
                        final entry = visibleEntries[idx];
                        final prev = idx > 0 ? visibleEntries[idx - 1] : null;
                        final next = idx + 1 < visibleEntries.length
                            ? visibleEntries[idx + 1]
                            : null;
                        final isActiveBubble =
                            state.isTaskActive && idx == visibleEntries.length - 1;
                        return Padding(
                          padding: EdgeInsets.only(
                            top: prev != null && prev.kind == entry.kind
                                ? 4
                                : VoidSpacing.sm,
                            bottom: next != null && next.kind == entry.kind
                                ? 0
                                : 2,
                          ),
                          child: _ChatEntry(
                            entry: entry,
                            isActive: isActiveBubble,
                            activeLabel: state.brainLabel,
                            expanded: _expandedStepEntryIds.contains(entry.id),
                            onToggleSteps: () => _toggleStepsExpanded(entry.id),
                            onLongPress: entry.kind == 'user'
                                ? null
                                : () => _showBubbleActions(entry.title),
                          ),
                        );
                      }

                      final trailingOffset = idx - visibleEntries.length;
                      if (showPendingBubble && trailingOffset == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(top: VoidSpacing.sm),
                          child: _WorkingBubble(label: state.brainLabel),
                        );
                      }

                      final confirm = state.pendingConfirm!;
                      return Padding(
                        padding: const EdgeInsets.only(top: VoidSpacing.sm),
                        child: _InlineSafetyConfirmCard(
                          confirm: confirm,
                          onDeny: () => unawaited(ctrl.replyToConfirm(false)),
                          onApprove: () => unawaited(ctrl.replyToConfirm(true)),
                        ),
                      );
                    },
                  ),
          ),

          _buildComposer(c, state, ctrl),
        ],
      ),
      ),
    );
  }

  Widget _buildComposer(
    VoidColors c,
    SkydiveState state,
    SkydiveController ctrl,
  ) {
    if (state.isLiveVoiceActive) {
      final isMuted =
          state.isVoiceMuted || state.voicePhase == SkydiveVoicePhase.muted;
      final isSpeaking =
          state.isVoicePlaying || state.voicePhase == SkydiveVoicePhase.speaking;
      final barColor = isMuted
          ? c.inkMuted
          : (isSpeaking ? c.online : c.inkPrimary);
      return Container(
        decoration: BoxDecoration(
          color: c.canvas,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.md,
              VoidSpacing.xs + 2,
              VoidSpacing.md,
              VoidSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(
                      horizontal: VoidSpacing.lg,
                    ),
                    decoration: BoxDecoration(
                      color: c.surface2,
                      borderRadius: VoidRadii.pillAll,
                      border: Border.all(
                        color: isSpeaking ? c.borderStrong : c.border,
                      ),
                    ),
                    child: Row(
                      children: [
                        _KineticBars(color: barColor, active: !isMuted),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _voicePhaseLabel(state),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: VoidTypography.body.copyWith(
                              color: isMuted ? c.inkSecondary : c.inkPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: VoidSpacing.xs + 2),
                VoidIconButton(
                  icon: isMuted
                      ? Icons.mic_off_outlined
                      : Icons.mic_none_rounded,
                  tooltip: isMuted ? 'Unmute mic' : 'Mute mic',
                  size: 40,
                  iconSize: 19,
                  color: isMuted ? c.inkMuted : c.inkPrimary,
                  backgroundColor: isMuted ? c.surface3 : c.surface2,
                  bordered: true,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    ctrl.toggleVoiceMute();
                  },
                ),
                const SizedBox(width: VoidSpacing.xs + 2),
                VoidIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'End voice',
                  size: 40,
                  iconSize: 19,
                  color: c.destructive,
                  backgroundColor: c.destructiveSurface,
                  bordered: true,
                  onPressed: () {
                    HapticFeedback.mediumImpact();
                    unawaited(ctrl.toggleLiveVoice());
                  },
                ),
              ],
            ),
          ),
        ),
      );
    }

    final Widget trailingAction;
    if (state.isTaskActive) {
      trailingAction = VoidIconButton(
        icon: Icons.stop_rounded,
        tooltip: 'Stop',
        size: 40,
        iconSize: 19,
        color: c.destructive,
        backgroundColor: c.destructiveSurface,
        bordered: true,
        onPressed: () {
          HapticFeedback.heavyImpact();
          unawaited(ctrl.emergencyStop(source: 'stop_button'));
        },
      );
    } else if (state.isRecordingVoice) {
      trailingAction = VoidIconButton(
        icon: Icons.stop_rounded,
        tooltip: 'Stop voice input',
        size: 40,
        iconSize: 19,
        color: c.destructive,
        backgroundColor: c.destructiveSurface,
        bordered: true,
        onPressed: () {
          HapticFeedback.mediumImpact();
          unawaited(ctrl.stopVoiceInput(sendEnd: true));
        },
      );
    } else if (_hasText) {
      trailingAction = VoidIconButton(
        icon: Icons.arrow_upward_rounded,
        tooltip: 'Send',
        size: 40,
        iconSize: 19,
        color: c.accentInk,
        backgroundColor: c.accent,
        canRequestFocus: false,
        onPressed: () => unawaited(_submitPrompt()),
      );
    } else {
      trailingAction = VoidIconButton(
        icon: Icons.mic_none_rounded,
        tooltip: 'Live voice',
        size: 40,
        iconSize: 19,
        color: c.inkPrimary,
        backgroundColor: c.surface2,
        bordered: true,
        canRequestFocus: false,
        onPressed: () => unawaited(_toggleLiveVoice(ctrl, state)),
      );
    }

    return TextFieldTapRegion(
      key: const ValueKey<String>('skydive_composer_region'),
      child: Container(
        decoration: BoxDecoration(
          color: c.canvas,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.md,
              VoidSpacing.xs + 2,
              VoidSpacing.md,
              VoidSpacing.sm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('skydive_composer_text_field'),
                    controller: _promptCtrl,
                    focusNode: _focusNode,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    textCapitalization: TextCapitalization.sentences,
                    onSubmitted: (_) => unawaited(_submitPrompt()),
                    onTapOutside: (_) => _dismissKeyboard(onlyIfFocused: true),
                    cursorColor: c.inkPrimary,
                    style: VoidTypography.body.copyWith(color: c.inkPrimary),
                    decoration: InputDecoration(
                      hintText: state.isRecordingVoice
                          ? 'Listening...'
                          : 'Ask Void Agent...',
                      isDense: true,
                      filled: true,
                      fillColor: c.surface2,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: VoidSpacing.lg,
                        vertical: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: c.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: c.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: c.borderStrong),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: VoidSpacing.xs + 2),
                trailingAction,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyChatState extends StatelessWidget {
  const _EmptyChatState({
    required this.isConnected,
    required this.onPickPrompt,
    required this.onTapMark,
  });

  final bool isConnected;
  final ValueChanged<String> onPickPrompt;
  final VoidCallback onTapMark;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    const suggestions = <String>[
      'Open Chrome',
      'Open Settings',
      'Send a test message',
    ];

    return LayoutBuilder(
      builder: (_, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.xl,
          vertical: VoidSpacing.lg,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, constraints.maxHeight - VoidSpacing.lg * 2),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VoidBotOrb(
                  size: 46,
                  showStatusDot: false,
                  isConnected: isConnected,
                  tooltip: 'Void Agent settings',
                  onTap: onTapMark,
                ),
                const SizedBox(height: VoidSpacing.lg),
                Text(
                  'What should I do on your phone?',
                  textAlign: TextAlign.center,
                  style: VoidTypography.title.copyWith(
                    color: c.inkPrimary,
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: VoidSpacing.lg),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: VoidSpacing.sm,
                  runSpacing: VoidSpacing.sm,
                  children: suggestions.map((label) {
                    return InkWell(
                      borderRadius: VoidRadii.pillAll,
                      onTap: () => onPickPrompt(label),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: VoidSpacing.md + 2,
                          vertical: VoidSpacing.sm,
                        ),
                        decoration: BoxDecoration(
                          color: c.surface1,
                          borderRadius: VoidRadii.pillAll,
                          border: Border.all(color: c.borderStrong),
                        ),
                        child: Text(
                          label,
                          style: VoidTypography.meta.copyWith(
                            color: c.inkPrimary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatEntry extends StatelessWidget {
  const _ChatEntry({
    required this.entry,
    required this.isActive,
    required this.activeLabel,
    required this.expanded,
    required this.onToggleSteps,
    this.onLongPress,
  });

  final SkydiveTimelineEntry entry;
  final bool isActive;
  final String activeLabel;
  final bool expanded;
  final VoidCallback onToggleSteps;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);

    if (entry.kind == 'user') {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.78,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.md + 2,
            vertical: VoidSpacing.sm + 2,
          ),
          decoration: BoxDecoration(
            color: c.bubbleOutgoing,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(6),
            ),
          ),
          child: Text(
            entry.title,
            style: VoidTypography.body.copyWith(
              color: c.bubbleOutgoingInk,
              fontSize: 14.5,
              height: 1.38,
            ),
          ),
        ),
      );
    }

    if (entry.kind == 'safety') {
      return Center(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: VoidSpacing.md,
            vertical: 5,
          ),
          decoration: BoxDecoration(
            color: c.surface1,
            borderRadius: VoidRadii.pillAll,
            border: Border.all(color: c.border),
          ),
          child: Text(
            entry.title,
            style: VoidTypography.micro.copyWith(
              color: entry.outcome == 'block' ? c.destructive : c.inkSecondary,
              fontSize: 11.5,
            ),
          ),
        ),
      );
    }

    final showStepsPill = entry.steps.isNotEmpty || isActive;
    final bodyText = entry.title.trim();
    final isError = entry.kind == 'error';

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.84,
        ),
        child: Material(
          color: c.bubbleIncoming,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomRight: Radius.circular(18),
              bottomLeft: Radius.circular(6),
            ),
            side: BorderSide(
              color: isError
                  ? c.destructive.withValues(alpha: 0.45)
                  : c.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: VoidSpacing.md + 2,
                vertical: VoidSpacing.sm + 2,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showStepsPill) ...[
                    _StepsPill(
                      steps: entry.steps,
                      isActive: isActive,
                      activeLabel: activeLabel,
                      expanded: expanded,
                      onTap: entry.steps.isEmpty ? null : onToggleSteps,
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOut,
                      alignment: Alignment.topLeft,
                      child: expanded && entry.steps.isNotEmpty
                          ? Padding(
                              padding: const EdgeInsets.only(
                                top: VoidSpacing.sm,
                              ),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(VoidSpacing.sm + 2),
                                decoration: BoxDecoration(
                                  color: c.surface1,
                                  borderRadius: VoidRadii.smAll,
                                  border: Border.all(color: c.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: entry.steps.asMap().entries.map((kv) {
                                    final step = kv.value;
                                    final isLast =
                                        kv.key == entry.steps.length - 1;
                                    return Padding(
                                      padding: EdgeInsets.only(
                                        bottom: isLast ? 0 : 6,
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Padding(
                                            padding: const EdgeInsets.only(top: 5),
                                            child: Container(
                                              width: 5,
                                              height: 5,
                                              decoration: BoxDecoration(
                                                color: step.ok
                                                    ? c.online
                                                    : c.destructive,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  step.command,
                                                  style: VoidTypography.mono
                                                      .copyWith(
                                                    color: c.inkPrimary,
                                                    fontSize: 11.5,
                                                  ),
                                                ),
                                                if (step.note != null &&
                                                    step.note!.isNotEmpty)
                                                  Text(
                                                    step.note!,
                                                    style: VoidTypography.micro
                                                        .copyWith(
                                                      color: c.inkSecondary,
                                                      fontSize: 11,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }).toList(growable: false),
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    if (bodyText.isNotEmpty)
                      const SizedBox(height: VoidSpacing.sm),
                  ],
                  if (bodyText.isNotEmpty)
                    Text(
                      bodyText,
                      style: VoidTypography.body.copyWith(
                        color: isError ? c.destructive : c.bubbleIncomingInk,
                        fontSize: 14.5,
                        height: 1.4,
                      ),
                    ),
                  if (entry.detail != null &&
                      entry.detail!.isNotEmpty &&
                      !showStepsPill) ...[
                    const SizedBox(height: 3),
                    Text(
                      entry.detail!,
                      style: VoidTypography.micro.copyWith(
                        color: c.bubbleIncomingMeta,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WorkingBubble extends StatelessWidget {
  const _WorkingBubble({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final text = label == 'Working' ? 'Working...' : 'Thinking...';
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.md + 2,
          vertical: VoidSpacing.sm + 2,
        ),
        decoration: BoxDecoration(
          color: c.bubbleIncoming,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomRight: Radius.circular(18),
            bottomLeft: Radius.circular(6),
          ),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _KineticBars(color: c.inkPrimary),
            const SizedBox(width: 8),
            Text(
              text,
              style: VoidTypography.micro.copyWith(
                color: c.inkSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepsPill extends StatelessWidget {
  const _StepsPill({
    required this.steps,
    required this.isActive,
    required this.activeLabel,
    required this.expanded,
    this.onTap,
  });

  final List<SkydiveStepTrace> steps;
  final bool isActive;
  final String activeLabel;
  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final count = steps.length;
    final label = isActive
        ? (count > 0
            ? 'Working · Step ${count + 1}...'
            : (activeLabel == 'Working' ? 'Working...' : 'Thinking...'))
        : '$count ${count == 1 ? 'step' : 'steps'}';

    return InkWell(
      borderRadius: VoidRadii.pillAll,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: VoidRadii.pillAll,
          border: Border.all(color: c.borderStrong),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isActive) ...[
              _KineticBars(color: c.inkPrimary),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: VoidTypography.micro.copyWith(
                color: c.inkSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: 2),
              Icon(
                expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: c.inkMuted,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KineticBars extends StatefulWidget {
  const _KineticBars({
    required this.color,
    this.active = true,
  });

  final Color color;
  final bool active;

  @override
  State<_KineticBars> createState() => _KineticBarsState();
}

class _KineticBarsState extends State<_KineticBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (widget.active) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant _KineticBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.active && _ctrl.isAnimating) {
      _ctrl.stop();
      _ctrl.value = 0;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, _) {
        final t = _ctrl.value * math.pi * 2;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: List<Widget>.generate(3, (i) {
            final h = widget.active
                ? 4.0 + 6.5 * math.sin(t + i * 1.1).abs()
                : (i == 1 ? 8.0 : 5.0);
            return Padding(
              padding: EdgeInsets.only(right: i == 2 ? 0 : 2),
              child: Container(
                width: 2,
                height: h,
                decoration: BoxDecoration(
                  color: widget.color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

class _InlineSafetyConfirmCard extends StatelessWidget {
  const _InlineSafetyConfirmCard({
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
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.86,
        ),
        padding: const EdgeInsets.all(VoidSpacing.md),
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.borderStrong),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  'Confirm action',
                  style: VoidTypography.micro.copyWith(
                    color: c.inkSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  '${confirm.remainingSeconds}s',
                  style: VoidTypography.mono.copyWith(
                    color: c.inkMuted,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              confirm.summary,
              style: VoidTypography.body.copyWith(
                color: c.inkPrimary,
                fontSize: 14,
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
