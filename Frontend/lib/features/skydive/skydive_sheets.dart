import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/skydive/skydive_controller.dart';
import '../../core/skydive/skydive_protocol.dart';
import '../chats/chat_repository.dart';

/// Settings, Brain connection, BYOK credentials (SecureKeyVault), Safety Gate,
/// and local Memory configuration sheet.
class SkydiveSettingsSheet extends ConsumerStatefulWidget {
  const SkydiveSettingsSheet({super.key});

  @override
  ConsumerState<SkydiveSettingsSheet> createState() =>
      _SkydiveSettingsSheetState();
}

class _SkydiveSettingsSheetState extends ConsumerState<SkydiveSettingsSheet> {
  late SkydiveSettings _draft;
  late final TextEditingController _brainUrlCtrl;
  late final TextEditingController _byokKeyCtrl;
  late final TextEditingController _byokModelCtrl;
  late final TextEditingController _byokBaseUrlCtrl;
  late final TextEditingController _memoryCtrl;
  bool _obscureKey = true;

  @override
  void initState() {
    super.initState();
    _draft = ref.read(skydiveControllerProvider).settings;
    _brainUrlCtrl = TextEditingController(text: _draft.brainUrl);
    _byokKeyCtrl = TextEditingController(text: _draft.byokApiKey);
    _byokModelCtrl = TextEditingController(text: _draft.byokModel);
    _byokBaseUrlCtrl = TextEditingController(text: _draft.byokBaseUrl);
    _memoryCtrl = TextEditingController(text: _draft.memory);
  }

  @override
  void dispose() {
    _brainUrlCtrl.dispose();
    _byokKeyCtrl.dispose();
    _byokModelCtrl.dispose();
    _byokBaseUrlCtrl.dispose();
    _memoryCtrl.dispose();
    super.dispose();
  }

  String _backendRelayUrl() => SkydiveSettings.defaultBrainUrl;

  Future<void> _save({bool reconnect = true}) async {
    final updated = _draft.copyWith(
      brainUrl: _brainUrlCtrl.text.trim(),
      byokApiKey: _byokKeyCtrl.text.trim(),
      byokModel: _byokModelCtrl.text.trim().isNotEmpty
          ? _byokModelCtrl.text.trim()
          : _draft.byokProvider.defaultModel,
      byokBaseUrl: _byokBaseUrlCtrl.text.trim(),
      memory: _memoryCtrl.text.trim(),
    );
    await ref.read(skydiveControllerProvider.notifier).updateSettings(updated);
    if (reconnect) {
      await ref.read(skydiveControllerProvider.notifier).connect();
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: DraggableScrollableSheet(
          initialChildSize: 0.85,
          minChildSize: 0.5,
          maxChildSize: 0.94,
          expand: false,
          builder: (_, scrollCtrl) => Column(
            children: [
              const VoidSheetHeader(
                title: 'Skydive Settings',
                subtitle: 'Engine, safety gate & private on-device memory',
              ),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.all(VoidSpacing.lg),
                  children: [
                    _SectionLabel('ENGINE'),
                    const SizedBox(height: VoidSpacing.sm),
                    ...SkydiveEngineKind.values.map((engine) {
                      final selected = _draft.engine == engine;
                      final subtitle = switch (engine) {
                        SkydiveEngineKind.openSkydiveBrain =>
                          'Auto-connects to VoidChat Relay (built-in Brain or external URL)',
                        SkydiveEngineKind.standaloneByok =>
                          'Direct multimodal phone agent using your own API key (Keystore/Keychain)',
                        SkydiveEngineKind.demoDryRun =>
                          'Offline dry-run simulator to preview overlays & safety confirmations',
                      };
                      return Padding(
                        padding: const EdgeInsets.only(bottom: VoidSpacing.sm),
                        child: InkWell(
                          borderRadius: VoidRadii.mdAll,
                          onTap: () => setState(
                            () => _draft = _draft.copyWith(engine: engine),
                          ),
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
                                        engine.label,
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
                        ),
                      );
                    }),
                    const SizedBox(height: VoidSpacing.md),
                    if (_draft.engine == SkydiveEngineKind.openSkydiveBrain) ...[
                      _SectionLabel('OPEN SKYDIVE BRAIN ENDPOINT'),
                      const SizedBox(height: VoidSpacing.sm),
                      VoidTextField(
                        controller: _brainUrlCtrl,
                        label: 'WebSocket URL (leave empty for VoidChat Relay)',
                        hint: SkydiveSettings.defaultBrainUrl,
                        keyboardType: TextInputType.url,
                      ),
                      const SizedBox(height: VoidSpacing.sm),
                      Wrap(
                        spacing: VoidSpacing.sm,
                        runSpacing: VoidSpacing.xs,
                        children: [
                          _PresetChip(
                            label: 'VoidChat Relay (Default)',
                            onTap: () => _brainUrlCtrl.text = _backendRelayUrl(),
                          ),
                          _PresetChip(
                            label: 'Local / ADB Reverse',
                            onTap: () => _brainUrlCtrl.text =
                                'ws://127.0.0.1:8765/v1/session',
                          ),
                          _PresetChip(
                            label: 'Emulator (10.0.2.2)',
                            onTap: () => _brainUrlCtrl.text =
                                'ws://10.0.2.2:8765/v1/session',
                          ),
                        ],
                      ),
                      const SizedBox(height: VoidSpacing.md),
                    ],
                    if (_draft.engine == SkydiveEngineKind.standaloneByok) ...[
                      _SectionLabel('DIRECT MODEL (BYOK)'),
                      const SizedBox(height: VoidSpacing.sm),
                      Wrap(
                        spacing: VoidSpacing.sm,
                        runSpacing: VoidSpacing.sm,
                        children: SkydiveByokProvider.values.map((p) {
                          final sel = _draft.byokProvider == p;
                          return ChoiceChip(
                            label: Text(p.label),
                            selected: sel,
                            selectedColor: c.surface3,
                            backgroundColor: c.surface1,
                            side: BorderSide(
                              color: sel ? c.inkPrimary : c.border,
                            ),
                            labelStyle: VoidTypography.micro.copyWith(
                              color: sel ? c.inkPrimary : c.inkSecondary,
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
                        controller: _byokModelCtrl,
                        label: 'Model ID',
                        hint: _draft.byokProvider.defaultModel,
                      ),
                      const SizedBox(height: VoidSpacing.md),
                      VoidTextField(
                        controller: _byokKeyCtrl,
                        label: 'API Key (Keystore / Keychain only)',
                        hint: 'Paste API key',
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
                      if (_draft.byokProvider == SkydiveByokProvider.custom) ...[
                        const SizedBox(height: VoidSpacing.md),
                        VoidTextField(
                          controller: _byokBaseUrlCtrl,
                          label: 'Custom OpenAI-Compatible Base URL',
                          hint: 'http://10.0.2.2:11434/v1',
                          keyboardType: TextInputType.url,
                        ),
                      ],
                      const SizedBox(height: VoidSpacing.md),
                    ],
                    const VoidDivider(),
                    const SizedBox(height: VoidSpacing.md),
                    _SectionLabel('SAFETY GATE'),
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
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Confirm every action'),
                      subtitle: const Text(
                        'Pause for approval before every tap or key',
                      ),
                      value: _draft.confirmEveryAction,
                      activeTrackColor: c.accent,
                      onChanged: (v) => setState(
                        () => _draft = _draft.copyWith(confirmEveryAction: v),
                      ),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Verify each step'),
                      subtitle: const Text(
                        'Check screen after each mutating action',
                      ),
                      value: _draft.checkSteps,
                      activeTrackColor: c.accent,
                      onChanged: (v) => setState(
                        () => _draft = _draft.copyWith(checkSteps: v),
                      ),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show screen guides & tap ripples'),
                      subtitle: const Text(
                        'Draw highlight boxes and arrows on screen',
                      ),
                      value: _draft.drawEnabled,
                      activeTrackColor: c.accent,
                      onChanged: (v) => setState(
                        () => _draft = _draft.copyWith(drawEnabled: v),
                      ),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Spoken voice output'),
                      subtitle: const Text(
                        'Play 24 kHz PCM16 voice replies from Brain',
                      ),
                      value: _draft.voiceOutEnabled,
                      activeTrackColor: c.accent,
                      onChanged: (v) => setState(
                        () => _draft = _draft.copyWith(voiceOutEnabled: v),
                      ),
                    ),
                    const VoidDivider(),
                    const SizedBox(height: VoidSpacing.md),
                    _SectionLabel('LOCAL MEMORY (PRIVATE ON DEVICE)'),
                    const SizedBox(height: VoidSpacing.sm),
                    VoidTextField(
                      controller: _memoryCtrl,
                      hint: 'e.g. "I prefer Chrome, keep replies brief"',
                      maxLines: 3,
                      minLines: 2,
                      maxLength: 2000,
                    ),
                    const SizedBox(height: VoidSpacing.xl),
                    VoidButton(
                      label: 'Save & Connect',
                      icon: Icons.check_rounded,
                      onPressed: () => unawaited(_save(reconnect: true)),
                    ),
                    const SizedBox(height: VoidSpacing.lg),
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

/// Task History & Replay bottom sheet.
class SkydiveHistorySheet extends ConsumerWidget {
  const SkydiveHistorySheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final history = ref.watch(skydiveControllerProvider).history;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.65,
        child: Column(
          children: [
            VoidSheetHeader(
              title: 'Task History',
              subtitle: 'Stored locally on device',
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
                        'No completed tasks yet.',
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
                            tooltip: 'Replay task',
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

/// Power-user collapsible Trace sheet (latency clocks + captured AX elements).
class SkydiveTraceSheet extends ConsumerWidget {
  const SkydiveTraceSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final state = ref.watch(skydiveControllerProvider);

    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          children: [
            VoidSheetHeader(
              title: 'Protocol Trace',
              subtitle:
                  '${state.brainVersion ?? "No brain"} · ${state.lastElements.length} AX elements',
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(VoidSpacing.lg),
                children: [
                  _SectionLabel('LATENCY CLOCKS (MS)'),
                  const SizedBox(height: VoidSpacing.sm),
                  if (state.lastClocks.isEmpty)
                    Text(
                      'No clock reports recorded yet.',
                      style: VoidTypography.meta.copyWith(color: c.inkMuted),
                    )
                  else
                    ...state.lastClocks.take(10).map(
                          (cl) => Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: VoidSpacing.md,
                                vertical: VoidSpacing.sm,
                              ),
                              decoration: BoxDecoration(
                                color: c.surface2,
                                borderRadius: VoidRadii.smAll,
                                border: Border.all(color: c.border),
                              ),
                              child: Text(
                                'cmd ${cl.cmdId}  obs:${cl.obsMs?.toStringAsFixed(0) ?? "-"}  '
                                'inf:${cl.infMs?.toStringAsFixed(0) ?? "-"}  '
                                'disp:${cl.dispMs?.toStringAsFixed(0) ?? "-"}',
                                style: VoidTypography.mono.copyWith(
                                  color: c.inkSecondary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                  const SizedBox(height: VoidSpacing.lg),
                  _SectionLabel('ACCESSIBILITY ELEMENTS (#1..#${state.lastElements.length})'),
                  const SizedBox(height: VoidSpacing.sm),
                  if (state.lastElements.isEmpty)
                    Text(
                      'Capture a screen with Accessibility enabled to inspect UI nodes.',
                      style: VoidTypography.meta.copyWith(color: c.inkMuted),
                    )
                  else
                    ...state.lastElements.take(40).map(
                          (el) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '#${el.n} [${el.role}] "${el.displayText}" (${el.x},${el.y} ${el.w}x${el.h})',
                              style: VoidTypography.mono.copyWith(
                                color: c.inkSecondary,
                                fontSize: 11,
                              ),
                            ),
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

/// Share a Skydive Answer Card into any VoidChat conversation through E2EE `ChatRepository`.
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
              title: 'Share to Chat (E2EE)',
              subtitle: 'Sends encrypted via VoidChat',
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
                      final avatarUrl =
                          conv.type == 'group' ? conv.avatarUrl : conv.peerAvatarUrl;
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
                                  text: '[Skydive]\n$text',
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

class _PresetChip extends StatelessWidget {
  const _PresetChip({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return InkWell(
      borderRadius: VoidRadii.pillAll,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: VoidRadii.pillAll,
          border: Border.all(color: c.borderStrong),
        ),
        child: Text(
          label,
          style: VoidTypography.micro.copyWith(color: c.inkPrimary),
        ),
      ),
    );
  }
}
