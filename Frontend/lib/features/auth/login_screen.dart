import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import 'auth_notifier.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _localError;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim().replaceFirst(RegExp(r'^@'), '');
    final password = _passwordController.text;

    if (username.length < 3) {
      setState(() => _localError = 'Enter a valid @username.');
      return;
    }
    if (password.isEmpty) {
      setState(() => _localError = 'Enter your password.');
      return;
    }

    setState(() => _localError = null);
    FocusScope.of(context).unfocus();
    await ref.read(authFlowProvider.notifier).login(
          username: username,
          password: password,
        );
  }

  @override
  Widget build(BuildContext context) {
    final c = VoidColors.of(context);
    final authFlow = ref.watch(authFlowProvider);
    final error = _localError ?? authFlow.error;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: VoidSpacing.xl,
              vertical: VoidSpacing.xxl,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c.inkPrimary,
                          borderRadius: VoidRadii.smAll,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          'V',
                          style: VoidTypography.title.copyWith(
                            color: c.inkInverse,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: VoidSpacing.sm + 2),
                      Text(
                        'VoidChat',
                        style: VoidTypography.title.copyWith(color: c.inkPrimary),
                      ),
                    ],
                  ),
                  const SizedBox(height: VoidSpacing.xxl),
                  Text(
                    'Sign in',
                    style: VoidTypography.display.copyWith(color: c.inkPrimary),
                  ),
                  const SizedBox(height: VoidSpacing.xs + 2),
                  Text(
                    'End-to-end encrypted messaging. No phone number required.',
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
                    onChanged: (_) {
                      if (_localError != null) setState(() => _localError = null);
                      ref.read(authFlowProvider.notifier).clearError();
                    },
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _passwordController,
                    label: 'Password',
                    hint: 'Enter password',
                    prefixIcon: Icons.lock_outline_rounded,
                    obscureText: _obscurePassword,
                    textInputAction: TextInputAction.done,
                    enabled: !authFlow.isSubmitting,
                    onSubmitted: (_) => _submit(),
                    onChanged: (_) {
                      if (_localError != null) setState(() => _localError = null);
                      ref.read(authFlowProvider.notifier).clearError();
                    },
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
                    label: 'Sign in',
                    isLoading: authFlow.isSubmitting,
                    onPressed: _submit,
                  ),
                  const SizedBox(height: VoidSpacing.md),
                  Align(
                    alignment: Alignment.center,
                    child: TextButton(
                      onPressed: authFlow.isSubmitting
                          ? null
                          : () {
                              ref.read(authFlowProvider.notifier).clearError();
                              context.push('/auth/recover');
                            },
                      style: TextButton.styleFrom(
                        foregroundColor: c.inkSecondary,
                        textStyle: VoidTypography.meta,
                      ),
                      child: const Text('Reset password with recovery key'),
                    ),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  const VoidDivider(),
                  const SizedBox(height: VoidSpacing.lg),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: VoidSpacing.xs,
                    children: [
                      Text(
                        'New to VoidChat?',
                        style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                      ),
                      TextButton(
                        onPressed: authFlow.isSubmitting
                            ? null
                            : () {
                                ref.read(authFlowProvider.notifier).clearError();
                                context.go('/auth/register');
                              },
                        style: TextButton.styleFrom(
                          foregroundColor: c.inkPrimary,
                          textStyle: VoidTypography.meta.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: VoidSpacing.sm,
                            vertical: VoidSpacing.xs,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Create account'),
                      ),
                    ],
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
