import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import 'auth_notifier.dart';

class RecoveryKeyScreen extends ConsumerStatefulWidget {
  const RecoveryKeyScreen({super.key});

  @override
  ConsumerState<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

class _RecoveryKeyScreenState extends ConsumerState<RecoveryKeyScreen> {
  bool _confirmed = false;
  bool _copied = false;

  List<String> _chunkKey(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    final chunks = <String>[];
    for (var i = 0; i < cleaned.length; i += 4) {
      final end = (i + 4 <= cleaned.length) ? i + 4 : cleaned.length;
      chunks.add(cleaned.substring(i, end));
    }
    return chunks;
  }

  Future<void> _copyKey(String raw) async {
    final formatted = _chunkKey(raw).join(' ');
    await Clipboard.setData(ClipboardData(text: formatted));
    HapticFeedback.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Recovery key copied to clipboard')),
    );
  }

  void _continue() {
    ref.read(pendingRecoveryKeyProvider.notifier).clear();
    context.go('/chats');
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final key = ref.watch(pendingRecoveryKeyProvider) ?? '';
    final chunks = _chunkKey(key);

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Save recovery key'),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(VoidSpacing.xl),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Shown once',
                    style: VoidTypography.display.copyWith(color: c.inkPrimary),
                  ),
                  const SizedBox(height: VoidSpacing.sm),
                  Text(
                    'Store this key offline. VoidChat cannot reset your password without it.',
                    style: VoidTypography.body.copyWith(color: c.inkSecondary),
                  ),
                  const SizedBox(height: VoidSpacing.xl),
                  Container(
                    padding: const EdgeInsets.all(VoidSpacing.lg),
                    decoration: BoxDecoration(
                      color: c.surface1,
                      borderRadius: VoidRadii.lgAll,
                      border: Border.all(color: c.borderStrong, width: 1),
                    ),
                    child: GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: chunks.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 4,
                        mainAxisSpacing: VoidSpacing.sm,
                        crossAxisSpacing: VoidSpacing.sm,
                        childAspectRatio: 2.3,
                      ),
                      itemBuilder: (context, index) {
                        return Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.surface2,
                            borderRadius: VoidRadii.smAll,
                            border: Border.all(color: c.border, width: 1),
                          ),
                          child: Text(
                            chunks[index],
                            style: VoidTypography.mono.copyWith(
                              color: c.inkPrimary,
                              fontSize: 12,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.md),
                  VoidButton(
                    label: _copied ? 'Copied' : 'Copy recovery key',
                    variant: VoidButtonVariant.secondary,
                    icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
                    onPressed: key.isEmpty ? null : () => _copyKey(key),
                  ),
                  const Spacer(),
                  InkWell(
                    borderRadius: VoidRadii.mdAll,
                    onTap: () => setState(() => _confirmed = !_confirmed),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: VoidSpacing.md,
                        vertical: VoidSpacing.md,
                      ),
                      decoration: BoxDecoration(
                        color: c.surface1,
                        borderRadius: VoidRadii.mdAll,
                        border: Border.all(
                          color: _confirmed ? c.borderStrong : c.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 20,
                            height: 20,
                            child: Checkbox(
                              value: _confirmed,
                              onChanged: (v) =>
                                  setState(() => _confirmed = v ?? false),
                              activeColor: c.accent,
                              checkColor: c.accentInk,
                              side: BorderSide(color: c.borderStrong, width: 1.2),
                            ),
                          ),
                          const SizedBox(width: VoidSpacing.md),
                          Expanded(
                            child: Text(
                              'I saved my recovery key somewhere safe',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.md),
                  VoidButton(
                    label: 'Continue to VoidChat',
                    onPressed: _confirmed ? _continue : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
