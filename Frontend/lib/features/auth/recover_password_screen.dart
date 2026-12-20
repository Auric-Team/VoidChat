import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import 'auth_notifier.dart';

class RecoverPasswordScreen extends ConsumerStatefulWidget {
  const RecoverPasswordScreen({super.key});

  @override
  ConsumerState<RecoverPasswordScreen> createState() =>
      _RecoverPasswordScreenState();
}

class _RecoverPasswordScreenState extends ConsumerState<RecoverPasswordScreen> {
  final _usernameController = TextEditingController();
  final _recoveryKeyController = TextEditingController();
  final _newPasswordController = TextEditingController();
  bool _obscurePassword = true;
  String? _localError;

  @override
  void dispose() {
    _usernameController.dispose();
    _recoveryKeyController.dispose();
    _newPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim().replaceFirst(RegExp(r'^@'), '');
    final recoveryKey = _recoveryKeyController.text.replaceAll(RegExp(r'\s+'), '');
    final newPassword = _newPasswordController.text;

    if (username.length < 3) {
      setState(() => _localError = 'Enter a valid @username.');
      return;
    }
    if (recoveryKey.length < 32) {
      setState(() => _localError = 'Enter your full 64-character recovery key.');
      return;
    }
    if (newPassword.length < 8) {
      setState(() => _localError = 'New password must be at least 8 characters.');
      return;
    }

    setState(() => _localError = null);
    FocusScope.of(context).unfocus();
    final ok = await ref.read(authFlowProvider.notifier).recoverPassword(
          username: username,
          recoveryKey: recoveryKey,
          newPassword: newPassword,
        );
    if (!mounted || !ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Password updated. Sign in with your new password.')),
    );
    context.go('/auth/login');
  }

  void _clearErrors() {
    if (_localError != null) setState(() => _localError = null);
    ref.read(authFlowProvider.notifier).clearError();
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final authFlow = ref.watch(authFlowProvider);
    final error = _localError ?? authFlow.error;

    return Scaffold(
      appBar: AppBar(
        leading: VoidIconButton(
          icon: Icons.arrow_back_rounded,
          onPressed: () => context.pop(),
        ),
        title: const Text('Recover account'),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(VoidSpacing.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Reset password',
                    style: VoidTypography.display.copyWith(color: c.inkPrimary),
                  ),
                  const SizedBox(height: VoidSpacing.xs + 2),
                  Text(
                    'All active device sessions will be revoked after reset.',
                    style: VoidTypography.body.copyWith(color: c.inkSecondary),
                  ),
                  const SizedBox(height: VoidSpacing.xl),
                  VoidTextField(
                    controller: _usernameController,
                    label: 'Username',
                    hint: 'handle',
                    prefixIcon: Icons.alternate_email_rounded,
                    textInputAction: TextInputAction.next,
                    enabled: !authFlow.isSubmitting,
                    onChanged: (_) => _clearErrors(),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _recoveryKeyController,
                    label: 'Recovery key',
                    hint: '64-character hex key',
                    maxLines: 2,
                    minLines: 2,
                    textInputAction: TextInputAction.next,
                    enabled: !authFlow.isSubmitting,
                    onChanged: (_) => _clearErrors(),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _newPasswordController,
                    label: 'New password',
                    hint: 'At least 8 characters',
                    prefixIcon: Icons.lock_outline_rounded,
                    obscureText: _obscurePassword,
                    textInputAction: TextInputAction.done,
                    enabled: !authFlow.isSubmitting,
                    onSubmitted: (_) => _submit(),
                    onChanged: (_) => _clearErrors(),
                    suffix: IconButton(
                      onPressed: () {
                        setState(() => _obscurePassword = !_obscurePassword);
                      },
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                        color: c.inkSecondary,
                      ),
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: VoidSpacing.md),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: VoidSpacing.md,
                        vertical: VoidSpacing.sm + 2,
                      ),
                      decoration: BoxDecoration(
                        color: c.destructiveSurface,
                        borderRadius: VoidRadii.mdAll,
                        border: Border.all(
                          color: c.destructive.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        error,
                        style: VoidTypography.meta.copyWith(color: c.destructive),
                      ),
                    ),
                  ],
                  const SizedBox(height: VoidSpacing.xl),
                  VoidButton(
                    label: 'Reset password',
                    isLoading: authFlow.isSubmitting,
                    onPressed: _submit,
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
