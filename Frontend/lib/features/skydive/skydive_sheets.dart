import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/skydive/skydive_controller.dart';
import '../../core/skydive/skydive_protocol.dart';
import '../chats/chat_repository.dart';

/// Clean 3-section Void Agent settings sheet:
/// 1. AI Brain (Auto Server Brain vs Direct API Key)
/// 2. Control Mode (Drive / Guide / Dry-Run)
/// 3. Session (Permissions, Clear conversation, Recent tasks)
class SkydiveSettingsSheet extends ConsumerStatefulWidget {
  const SkydiveSettingsSheet({super.key});

  @override
  ConsumerState<SkydiveSettingsSheet> createState() =>
      _SkydiveSettingsSheetState();
}

class _SkydiveSettingsSheetState extends ConsumerState<SkydiveSettingsSheet> {
  late SkydiveSettings _draft;
  late final TextEditingController _byokKeyCtrl;
  late final TextEditingController _byokModelCtrl;
  late final TextEditingController _byokBaseUrlCtrl;
  bool _obscureKey = true;
  bool _micGranted = false;
  bool _overlayGranted = false;

  bool get _usingDirectKey => _draft.engine == SkydiveEngineKind.standaloneByok;

  @override
  void initState() {
    super.initState();
    _draft = ref.read(skydiveControllerProvider).settings;
    _byokKeyCtrl = TextEditingController(text: _draft.byokApiKey);
    _byokModelCtrl = TextEditingController(text: _draft.byokModel);
    _byokBaseUrlCtrl = TextEditingController(text: _draft.byokBaseUrl);
    unawaited(_loadPermissions());
  }

  Future<void> _loadPermissions() async {
    try {
      final mic = await Permission.microphone.status;
      final overlay = await Permission.systemAlertWindow.status;
      if (!mounted) return;
      setState(() {
        _micGranted = mic.isGranted || mic.isLimited;
        _overlayGranted = overlay.isGranted;
      });
    } catch (_) {
      // Test / desktop environments without permission plugin.
    }
  }

  @override
  void dispose() {
    _byokKeyCtrl.dispose();
    _byokModelCtrl.dispose();
    _byokBaseUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final trimmedKey = _byokKeyCtrl.text.trim();
    final updated = _draft.copyWith(
      driveConsent:
          _draft.mode == SkydiveMode.drive ? true : _draft.driveConsent,
      byokApiKey: trimmedKey,
      byokModel: _byokModelCtrl.text.trim().isNotEmpty
          ? _byokModelCtrl.text.trim()
          : _draft.byokProvider.defaultModel,
      byokBaseUrl: _byokBaseUrlCtrl.text.trim(),
    );
    await ref.read(skydiveControllerProvider.notifier).updateSettings(updated);
    if (!ref.read(skydiveControllerProvider).isConnected) {
      await ref.read(skydiveControllerProvider.notifier).connect();
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final state = ref.watch(skydiveControllerProvider);
    final ctrl = ref.read(skydiveControllerProvider.notifier);

    final modeCaption = switch (_draft.mode) {
      SkydiveMode.drive =>
        'Controls apps autonomously with safety confirmations',
      SkydiveMode.guide => 'Highlights targets on screen without tapping',
      SkydiveMode.dryRun => 'Simulates actions without touching your phone',
    };

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          expand: false,
          builder: (_, scrollCtrl) => Column(
            children: [
              const VoidSheetHeader(
                title: 'Void Agent',
                subtitle: 'Model, control mode & session',
              ),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.all(VoidSpacing.lg),
                  children: [
                    // 1. AI BRAIN
                    const _SectionLabel('AI BRAIN'),
                    const SizedBox(height: VoidSpacing.sm),
                    _BrainOptionRow(
                      title: 'Auto Server Brain',
                      subtitle:
                          'VoidChat Relay (auto-routes full 30-step vision when a key is set)',
                      selected: !_usingDirectKey &&
                          _draft.engine != SkydiveEngineKind.demoDryRun,
                      onTap: () => setState(() {
                        _draft = _draft.copyWith(
                          engine: SkydiveEngineKind.openSkydiveBrain,
                        );
                      }),
                    ),
                    const SizedBox(height: VoidSpacing.sm),
                    _BrainOptionRow(
                      title: 'Direct API Key',
                      subtitle:
                          'Gemini, OpenAI, Anthropic, or OpenRouter (stored in Keystore)',
                      selected: _usingDirectKey,
                      onTap: () => setState(() {
                        _draft = _draft.copyWith(
                          engine: SkydiveEngineKind.standaloneByok,
                        );
                      }),
                    ),
                    if (_usingDirectKey) ...[
                      const SizedBox(height: VoidSpacing.md),
                      Wrap(
                        spacing: VoidSpacing.xs + 2,
                        runSpacing: VoidSpacing.xs + 2,
                        children: SkydiveByokProvider.values.map((p) {
                          final sel = _draft.byokProvider == p;
                          return ChoiceChip(
                            label: Text(
                              switch (p) {
                                SkydiveByokProvider.gemini => 'Gemini',
                                SkydiveByokProvider.openai => 'OpenAI',
                                SkydiveByokProvider.anthropic => 'Anthropic',
                                SkydiveByokProvider.openrouter => 'OpenRouter',
                                SkydiveByokProvider.custom => 'Custom',
                              },
                            ),
                            selected: sel,
                            selectedColor: c.surface3,
                            backgroundColor: c.surface1,
                            side: BorderSide(
                              color: sel ? c.inkPrimary : c.border,
                            ),
                            labelStyle: VoidTypography.micro.copyWith(
                              color: sel ? c.inkPrimary : c.inkSecondary,
                              fontWeight:
                                  sel ? FontWeight.w600 : FontWeight.w500,
                            ),
                            onSelected: (_) {
                              setState(() {
                                _draft = _draft.copyWith(
                                  byokProvider: p,
                                  byokModel: p.defaultModel,
                                );
                                _byokModelCtrl.text = p.defaultModel;
                              });
                            },
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: VoidSpacing.md),
                      VoidTextField(
                        controller: _byokKeyCtrl,
                        label: 'API key',
                        hint: 'Paste provider API key',
                        obscureText: _obscureKey,
                        suffix: IconButton(
                          icon: Icon(
                            _obscureKey
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            size: 18,
                            color: c.inkMuted,
                          ),
                          onPressed: () =>
                              setState(() => _obscureKey = !_obscureKey),
                        ),
                      ),
                      const SizedBox(height: VoidSpacing.sm + 2),
                      VoidTextField(
                        controller: _byokModelCtrl,
                        label: 'Model',
                        hint: _draft.byokProvider.defaultModel,
                      ),
                      if (_draft.byokProvider == SkydiveByokProvider.custom) ...[
                        const SizedBox(height: VoidSpacing.sm + 2),
                        VoidTextField(
                          controller: _byokBaseUrlCtrl,
                          label: 'Base URL',
                          hint: 'https://openrouter.ai/api/v1',
                          keyboardType: TextInputType.url,
                        ),
                      ],
                    ],

                    const SizedBox(height: VoidSpacing.lg),
                    const VoidDivider(),
                    const SizedBox(height: VoidSpacing.lg),

                    // 2. CONTROL MODE
                    const _SectionLabel('CONTROL MODE'),
                    const SizedBox(height: VoidSpacing.sm),
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: c.surface1,
                        borderRadius: VoidRadii.pillAll,
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: <SkydiveMode>[
                          SkydiveMode.drive,
                          SkydiveMode.guide,
                          SkydiveMode.dryRun,
                        ].map((m) {
                          final selected = _draft.mode == m;
                          return Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  final nextEngine = m == SkydiveMode.dryRun &&
                                          _draft.engine ==
                                              SkydiveEngineKind.demoDryRun
                                      ? SkydiveEngineKind.demoDryRun
                                      : (m != SkydiveMode.dryRun &&
                                              _draft.engine ==
                                                  SkydiveEngineKind.demoDryRun
                                          ? SkydiveEngineKind.openSkydiveBrain
                                          : _draft.engine);
                                  _draft = _draft.copyWith(
                                    mode: m,
                                    engine: nextEngine,
                                    driveConsent: m == SkydiveMode.drive
                                        ? true
                                        : _draft.driveConsent,
                                  );
                                });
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
                                    color:
                                        selected ? c.accentInk : c.inkSecondary,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(growable: false),
                      ),
                    ),
                    const SizedBox(height: VoidSpacing.xs + 2),
                    Text(
                      modeCaption,
                      style: VoidTypography.micro.copyWith(
                        color: c.inkSecondary,
                      ),
                    ),
                    const SizedBox(height: VoidSpacing.sm),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Ask before risky actions'),
                      subtitle: const Text(
                        'Confirm sends, deletes, sign-outs & payments',
                      ),
                      value: _draft.confirmations,
                      activeTrackColor: c.accent,
                      onChanged: (v) => setState(
                        () => _draft = _draft.copyWith(confirmations: v),
                      ),
                    ),
                    if (state.nativeStatus.isAndroid)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Floating status pill'),
                        subtitle: const Text(
                          'Keep overlay bar visible above other apps',
                        ),
                        value: state.hudPinned,
                        activeTrackColor: c.accent,
                        onChanged: (_) => unawaited(ctrl.toggleHudPinned()),
                      ),

                    const SizedBox(height: VoidSpacing.md),
                    const VoidDivider(),
                    const SizedBox(height: VoidSpacing.lg),

                    // 3. SESSION
                    const _SectionLabel('SESSION'),
                    const SizedBox(height: VoidSpacing.xs),
                    if (state.nativeStatus.isAndroid) ...[
                      _PermissionRow(
                        label: 'Accessibility',
                        granted: state.nativeStatus.accessibilityConnected,
                        onTap: () => unawaited(
                          ref
                              .read(skydiveNativeBridgeProvider)
                              .openAccessibilitySettings(),
                        ),
                      ),
                      _PermissionRow(
                        label: 'Overlay',
                        granted: state.nativeStatus.accessibilityConnected ||
                            _overlayGranted,
                        onTap: () async {
                          await Permission.systemAlertWindow.request();
                          await _loadPermissions();
                        },
                      ),
                      _PermissionRow(
                        label: 'Microphone',
                        granted: _micGranted,
                        onTap: () async {
                          final ok = await VoidPermissionService
                              .ensureMicrophone(context);
                          if (mounted) setState(() => _micGranted = ok);
                        },
                      ),
                      const SizedBox(height: VoidSpacing.xs),
                    ],
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.history_rounded,
                        size: 20,
                        color: c.inkSecondary,
                      ),
                      title: const Text('Recent tasks'),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: c.inkMuted,
                      ),
                      onTap: () {
                        Navigator.of(context).pop();
                        showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => const SkydiveHistorySheet(),
                        );
                      },
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: c.destructive,
                      ),
                      title: Text(
                        'Clear conversation',
                        style: TextStyle(color: c.destructive),
                      ),
                      onTap: () {
                        ctrl.clearTimeline();
                        Navigator.of(context).pop();
                      },
                    ),
                    const SizedBox(height: VoidSpacing.lg),
                    VoidButton(
                      label: 'Save',
                      icon: Icons.check_rounded,
                      onPressed: () => unawaited(_save()),
                    ),
                    const SizedBox(height: VoidSpacing.md),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Recent tasks bottom sheet (with replay).
class SkydiveHistorySheet extends ConsumerWidget {
  const SkydiveHistorySheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final history = ref.watch(skydiveControllerProvider).history;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.62,
        child: Column(
          children: [
            VoidSheetHeader(
              title: 'Recent tasks',
              subtitle: 'Stored on device',
              trailing: history.isEmpty
                  ? null
                  : TextButton(
                      onPressed: () => unawaited(
                        ref
                            .read(skydiveControllerProvider.notifier)
                            .clearHistory(),
                      ),
                      child: Text(
                        'Clear',
                        style: VoidTypography.meta.copyWith(
                          color: c.destructive,
                        ),
                      ),
                    ),
            ),
            Expanded(
              child: history.isEmpty
                  ? Center(
                      child: Text(
                        'No recent tasks.',
                        style: VoidTypography.meta.copyWith(color: c.inkMuted),
                      ),
                    )
                  : ListView.separated(
                      itemCount: history.length,
                      separatorBuilder: (_, _) => const VoidDivider(),
                      itemBuilder: (ctx, i) {
                        final item = history[i];
                        return ListTile(
                          title: Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${item.mode} · ${item.state}',
                            style: VoidTypography.micro.copyWith(
                              color: c.inkSecondary,
                            ),
                          ),
                          trailing: VoidIconButton(
                            icon: Icons.replay_rounded,
                            tooltip: 'Run again',
                            bordered: true,
                            size: 34,
                            iconSize: 16,
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              unawaited(
                                ref
                                    .read(skydiveControllerProvider.notifier)
                                    .sendPrompt(item.title, replay: true),
                              );
                            },
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Share a Void Agent reply into any VoidChat conversation (E2EE).
class SkydiveShareToChatSheet extends ConsumerWidget {
  const SkydiveShareToChatSheet({
    super.key,
    required this.text,
  });

  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final convsAsync = ref.watch(conversationsStreamProvider);
    final authHeaders = ref.watch(authHeadersProvider).asData?.value;

    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.56,
        child: Column(
          children: [
            const VoidSheetHeader(
              title: 'Share to chat',
              subtitle: 'Sends end-to-end encrypted',
            ),
            Expanded(
              child: convsAsync.when(
                loading: () => const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 1.6),
                  ),
                ),
                error: (_, _) => Center(
                  child: Text(
                    'Could not load conversations',
                    style: VoidTypography.meta.copyWith(color: c.inkMuted),
                  ),
                ),
                data: (convs) {
                  if (convs.isEmpty) {
                    return Center(
                      child: Text(
                        'No conversations yet.',
                        style: VoidTypography.meta.copyWith(color: c.inkMuted),
                      ),
                    );
                  }
                  return ListView.separated(
                    itemCount: convs.length,
                    separatorBuilder: (_, _) => const VoidDivider(),
                    itemBuilder: (ctx, idx) {
                      final conv = convs[idx];
                      final title = conv.type == 'group'
                          ? (conv.title ?? 'Group')
                          : (conv.peerDisplayName ??
                              conv.peerUsername ??
                              'Direct message');
                      final avatarUrl = conv.type == 'group'
                          ? conv.avatarUrl
                          : conv.peerAvatarUrl;
                      return ListTile(
                        leading: VoidAvatar(
                          displayName: title,
                          imageUrl: avatarUrl,
                          httpHeaders: authHeaders,
                          size: 38,
                          isGroup: conv.type == 'group',
                          showOnlineIndicator: false,
                        ),
                        title: Text(title),
                        trailing: Icon(
                          Icons.send_rounded,
                          size: 18,
                          color: c.inkSecondary,
                        ),
                        onTap: () async {
                          HapticFeedback.lightImpact();
                          Navigator.of(ctx).pop();
                          try {
                            await ref
                                .read(chatRepositoryProvider)
                                .sendTextMessage(
                                  conversationId: conv.id,
                                  text: '[Void Agent]\n$text',
                                );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Shared to $title')),
                              );
                            }
                          } catch (err) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Share failed: $err')),
                              );
                            }
                          }
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Text(
      text,
      style: VoidTypography.micro.copyWith(
        color: c.inkMuted,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.8,
      ),
    );
  }
}

class _BrainOptionRow extends StatelessWidget {
  const _BrainOptionRow({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return InkWell(
      borderRadius: VoidRadii.mdAll,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(VoidSpacing.md),
        decoration: BoxDecoration(
          color: selected ? c.surface2 : c.surface1,
          borderRadius: VoidRadii.mdAll,
          border: Border.all(
            color: selected ? c.inkPrimary : c.border,
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 18,
              color: selected ? c.inkPrimary : c.inkMuted,
            ),
            const SizedBox(width: VoidSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: VoidTypography.body.copyWith(
                      color: c.inkPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: VoidTypography.micro.copyWith(
                      color: c.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.label,
    required this.granted,
    required this.onTap,
  });

  final String label;
  final bool granted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return InkWell(
      borderRadius: VoidRadii.smAll,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: granted ? c.online : c.inkMuted,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: VoidSpacing.md),
            Expanded(
              child: Text(
                label,
                style: VoidTypography.body.copyWith(
                  color: c.inkPrimary,
                  fontSize: 14.5,
                ),
              ),
            ),
            Text(
              granted ? 'On' : 'Enable',
              style: VoidTypography.micro.copyWith(
                color: granted ? c.inkMuted : c.inkPrimary,
                fontWeight: granted ? FontWeight.w400 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
