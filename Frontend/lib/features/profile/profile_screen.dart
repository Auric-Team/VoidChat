import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/network/api_client.dart';
import '../auth/auth_notifier.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _openEditProfileSheet(
    BuildContext context,
    WidgetRef ref,
    AuthUserSession session,
  ) async {
    final nameController = TextEditingController(text: session.displayName);
    final bioController = TextEditingController(text: session.bio);
    var saving = false;
    String? error;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = VoidColors.of(ctx);
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const VoidSheetHeader(title: 'Edit profile'),
                  Padding(
                    padding: const EdgeInsets.all(VoidSpacing.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        VoidTextField(
                          controller: nameController,
                          label: 'Display name',
                          maxLength: 64,
                          enabled: !saving,
                        ),
                        const SizedBox(height: VoidSpacing.lg),
                        VoidTextField(
                          controller: bioController,
                          label: 'Bio',
                          hint: 'Short note about you',
                          maxLines: 3,
                          minLines: 2,
                          maxLength: 240,
                          enabled: !saving,
                        ),
                        if (error != null) ...[
                          const SizedBox(height: VoidSpacing.md),
                          Text(
                            error!,
                            style: VoidTypography.meta.copyWith(
                              color: c.destructive,
                            ),
                          ),
                        ],
                        const SizedBox(height: VoidSpacing.xl),
                        VoidButton(
                          label: 'Save changes',
                          isLoading: saving,
                          onPressed: () async {
                            final nextName = nameController.text.trim();
                            final nextBio = bioController.text.trim();
                            if (nextName.isEmpty) {
                              setSheetState(
                                () => error = 'Display name cannot be empty.',
                              );
                              return;
                            }
                            setSheetState(() {
                              saving = true;
                              error = null;
                            });
                            try {
                              final res = await ref
                                  .read(apiClientProvider)
                                  .patch<Map<String, dynamic>>(
                                '/api/users/me',
                                data: <String, dynamic>{
                                  'displayName': nextName,
                                  'bio': nextBio,
                                },
                              );
                              final user = res.data?['user'] as Map<String, dynamic>?;
                              final updated = session.copyWith(
                                displayName:
                                    (user?['displayName'] as String?) ?? nextName,
                                bio: (user?['bio'] as String?) ?? nextBio,
                              );
                              await ref
                                  .read(authStateProvider.notifier)
                                  .updateUser(updated);
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            } catch (err) {
                              setSheetState(() {
                                saving = false;
                                error = ApiClient.extractErrorMessage(
                                  err,
                                  fallback: 'Could not save profile.',
                                );
                              });
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    nameController.dispose();
    bioController.dispose();
  }

  Future<void> _showFingerprintSheet(
    BuildContext context,
    WidgetRef ref,
    AuthUserSession session,
  ) async {
    final fingerprint = await ref
        .read(e2eeServiceProvider)
        .formatIdentityFingerprint(session.identityPubKey);
    if (!context.mounted) return;

    final c = VoidColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const VoidSheetHeader(
              title: 'Identity fingerprint',
              subtitle: 'Ed25519 public identity key digest',
            ),
            Padding(
              padding: const EdgeInsets.all(VoidSpacing.xl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(VoidSpacing.lg),
                    decoration: BoxDecoration(
                      color: c.surface2,
                      borderRadius: VoidRadii.mdAll,
                      border: Border.all(color: c.borderStrong),
                    ),
                    child: Text(
                      fingerprint,
                      textAlign: TextAlign.center,
                      style: VoidTypography.mono.copyWith(
                        color: c.inkPrimary,
                        fontSize: 15,
                        height: 1.7,
                      ),
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.md),
                  VoidButton(
                    label: 'Copy fingerprint',
                    variant: VoidButtonVariant.secondary,
                    icon: Icons.copy_rounded,
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: fingerprint));
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmSignOut(BuildContext context, WidgetRef ref) async {
    final c = VoidColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Local message cache and device encryption keys will be wiped from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: c.inkSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Sign out', style: TextStyle(color: c.destructive)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(authFlowProvider.notifier).signOut();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = VoidColors.of(context);
    final session = ref.watch(authStateProvider).session;
    final themeMode = ref.watch(themeModeProvider);

    if (session == null) {
      return const Scaffold(body: SizedBox.shrink());
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          VoidIconButton(
            icon: Icons.edit_outlined,
            tooltip: 'Edit profile',
            onPressed: () => _openEditProfileSheet(context, ref, session),
          ),
          const SizedBox(width: VoidSpacing.sm),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(VoidSpacing.xl),
            child: Row(
              children: [
                VoidAvatar(
                  displayName: session.displayName,
                  imageUrl: session.avatarUrl,
                  size: 64,
                ),
                const SizedBox(width: VoidSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        session.displayName,
                        style: VoidTypography.title.copyWith(color: c.inkPrimary),
                      ),
                      const SizedBox(height: 2),
                      GestureDetector(
                        onTap: () {
                          unawaited(
                            Clipboard.setData(
                              ClipboardData(text: '@${session.username}'),
                            ),
                          );
                          HapticFeedback.selectionClick();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Handle copied')),
                          );
                        },
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '@${session.username}',
                              style: VoidTypography.meta.copyWith(
                                color: c.inkSecondary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.copy_rounded,
                              size: 13,
                              color: c.inkMuted,
                            ),
                          ],
                        ),
                      ),
                      if (session.bio.isNotEmpty) ...[
                        const SizedBox(height: VoidSpacing.sm),
                        Text(
                          session.bio,
                          style: VoidTypography.body.copyWith(
                            color: c.inkSecondary,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          const VoidDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.lg,
              VoidSpacing.lg,
              VoidSpacing.sm,
            ),
            child: Text(
              'APPEARANCE',
              style: VoidTypography.micro.copyWith(
                color: c.inkMuted,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.8,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: VoidSpacing.lg,
              vertical: VoidSpacing.xs,
            ),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.surface1,
                borderRadius: VoidRadii.mdAll,
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  _ThemeSegment(
                    label: 'Dark',
                    selected: themeMode == ThemeMode.dark,
                    onTap: () => ref
                        .read(themeModeProvider.notifier)
                        .setThemeMode(ThemeMode.dark),
                  ),
                  _ThemeSegment(
                    label: 'Light',
                    selected: themeMode == ThemeMode.light,
                    onTap: () => ref
                        .read(themeModeProvider.notifier)
                        .setThemeMode(ThemeMode.light),
                  ),
                  _ThemeSegment(
                    label: 'System',
                    selected: themeMode == ThemeMode.system,
                    onTap: () => ref
                        .read(themeModeProvider.notifier)
                        .setThemeMode(ThemeMode.system),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: VoidSpacing.lg),
          const VoidDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VoidSpacing.lg,
              VoidSpacing.lg,
              VoidSpacing.lg,
              VoidSpacing.xs,
            ),
            child: Text(
              'SECURITY',
              style: VoidTypography.micro.copyWith(
                color: c.inkMuted,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.8,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.fingerprint_rounded, size: 22),
            title: const Text('Identity fingerprint'),
            subtitle: const Text('Verify your Ed25519 public key'),
            trailing: Icon(Icons.chevron_right_rounded, color: c.inkMuted),
            onTap: () => _showFingerprintSheet(context, ref, session),
          ),
          const VoidDivider(indent: 56),
          ListTile(
            leading: const Icon(Icons.devices_outlined, size: 20),
            title: const Text('Active device'),
            subtitle: Text(
              session.deviceId,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: VoidTypography.mono.copyWith(
                color: c.inkSecondary,
                fontSize: 11,
              ),
            ),
          ),
          const VoidDivider(),
          Padding(
            padding: const EdgeInsets.all(VoidSpacing.lg),
            child: VoidButton(
              label: 'Sign out & wipe device keys',
              variant: VoidButtonVariant.destructive,
              icon: Icons.logout_rounded,
              onPressed: () => _confirmSignOut(context, ref),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemeSegment extends StatelessWidget {
  const _ThemeSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return Expanded(
      child: InkWell(
        borderRadius: VoidRadii.smAll,
        onTap: onTap,
        child: Container(
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.surface3 : Colors.transparent,
            borderRadius: VoidRadii.smAll,
            border: selected ? Border.all(color: c.borderStrong) : null,
          ),
          child: Text(
            label,
            style: VoidTypography.meta.copyWith(
              color: selected ? c.inkPrimary : c.inkSecondary,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
