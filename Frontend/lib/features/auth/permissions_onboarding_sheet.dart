import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import '../../core/crypto/e2ee_service.dart';
import '../../core/permissions/permission_service.dart';

const String kPermissionsOnboardedKey = 'permissions_onboarded_v1';

/// Shows the one-time monochrome Permissions Setup sheet strictly when:
/// 1. `permissions_onboarded_v1` has not yet been set in [keyVault], AND
/// 2. At least one core runtime permission is still ungranted.
///
/// If all permissions are already granted, marks onboarding done silently and
/// renders nothing. Returns `true` if the sheet was displayed.
Future<bool> maybeShowPermissionsOnboarding(
  BuildContext context, {
  required KeyVault keyVault,
  Future<List<VoidPermissionItem>> Function()? missingLoader,
  Future<void> Function(List<VoidPermissionItem> items)? requester,
}) async {
  final alreadyDone = await keyVault.read(kPermissionsOnboardedKey);
  if (alreadyDone == 'true') return false;

  final loader = missingLoader ?? VoidPermissionService.getMissingCorePermissions;
  final missing = await loader();
  if (missing.isEmpty) {
    await keyVault.write(kPermissionsOnboardedKey, 'true');
    return false;
  }

  if (!context.mounted) return false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    builder: (ctx) => _PermissionsOnboardingSheet(
      missing: missing,
      onAllow: () async {
        final req =
            requester ?? VoidPermissionService.requestMissingPermissions;
        await req(missing);
        await keyVault.write(kPermissionsOnboardedKey, 'true');
        if (ctx.mounted) Navigator.of(ctx).pop();
      },
      onSkip: () async {
        await keyVault.write(kPermissionsOnboardedKey, 'true');
        if (ctx.mounted) Navigator.of(ctx).pop();
      },
    ),
  );
  return true;
}

class _PermissionsOnboardingSheet extends StatefulWidget {
  const _PermissionsOnboardingSheet({
    required this.missing,
    required this.onAllow,
    required this.onSkip,
  });

  final List<VoidPermissionItem> missing;
  final Future<void> Function() onAllow;
  final Future<void> Function() onSkip;

  @override
  State<_PermissionsOnboardingSheet> createState() =>
      _PermissionsOnboardingSheetState();
}

class _PermissionsOnboardingSheetState
    extends State<_PermissionsOnboardingSheet> {
  bool _busy = false;

  Future<void> _handleAllow() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onAllow();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: VoidSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const VoidSheetHeader(
              title: 'Permissions setup',
              subtitle: 'Only requested once for calls, media & capture',
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: VoidSpacing.lg,
                  vertical: VoidSpacing.md,
                ),
                itemCount: widget.missing.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: VoidSpacing.sm),
                itemBuilder: (_, index) {
                  final item = widget.missing[index];
                  return Container(
                    padding: const EdgeInsets.all(VoidSpacing.md),
                    decoration: BoxDecoration(
                      color: c.surface1,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: c.border),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: c.surface2,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          alignment: Alignment.center,
                          child: Icon(item.icon, size: 19, color: c.inkPrimary),
                        ),
                        const SizedBox(width: VoidSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                item.title,
                                style: VoidTypography.body.copyWith(
                                  color: c.inkPrimary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                item.description,
                                style: VoidTypography.micro.copyWith(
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
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VoidSpacing.lg,
                VoidSpacing.xs,
                VoidSpacing.lg,
                VoidSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  VoidButton(
                    label: 'Allow access',
                    isLoading: _busy,
                    onPressed: _busy ? null : () => unawaited(_handleAllow()),
                  ),
                  const SizedBox(height: VoidSpacing.xs),
                  VoidButton(
                    label: 'Not now',
                    variant: VoidButtonVariant.ghost,
                    onPressed: _busy ? null : () => unawaited(widget.onSkip()),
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
