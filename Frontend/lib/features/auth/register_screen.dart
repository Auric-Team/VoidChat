import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/void_colors.dart';
import '../../app/theme/void_components.dart';
import '../../app/theme/void_typography.dart';
import 'auth_notifier.dart';

class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _displayNameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _localError;

  static final RegExp _usernamePattern = RegExp(r'^[a-z0-9._]{3,32}$');

  @override
  void dispose() {
    _displayNameController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final displayName = _displayNameController.text.trim();
    final username = _usernameController.text
        .trim()
        .replaceFirst(RegExp(r'^@'), '')
        .toLowerCase();
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (displayName.isEmpty) {
      setState(() => _localError = 'Display name is required.');
      return;
    }
    if (!_usernamePattern.hasMatch(username)) {
      setState(
        () => _localError =
            'Username must be 3–32 chars (lowercase letters, digits, dots, underscores).',
      );
      return;
    }
    if (email.isNotEmpty && (!email.contains('@') || !email.contains('.'))) {
      setState(() => _localError = 'Enter a valid email address or leave blank.');
      return;
    }
    if (password.length < 8) {
      setState(() => _localError = 'Password must be at least 8 characters.');
      return;
    }

    setState(() => _localError = null);
    FocusScope.of(context).unfocus();
    await ref.read(authFlowProvider.notifier).register(
          username: username,
          displayName: displayName,
          password: password,
          email: email.isEmpty ? null : email,
        );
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
                  Text(
                    'Create account',
                    style: VoidTypography.display.copyWith(color: c.inkPrimary),
                  ),
                  const SizedBox(height: VoidSpacing.xs + 2),
                  Text(
                    'Identity keys are generated locally on this device.',
                    style: VoidTypography.body.copyWith(color: c.inkSecondary),
                  ),
                  const SizedBox(height: VoidSpacing.xl),
                  VoidTextField(
                    controller: _displayNameController,
                    label: 'Display name',
                    hint: 'Sam Rivera',
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    maxLength: 64,
                    enabled: !authFlow.isSubmitting,
                    onChanged: (_) => _clearErrors(),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _usernameController,
                    label: 'Username',
                    hint: 'sam_r',
                    prefixIcon: Icons.alternate_email_rounded,
                    textInputAction: TextInputAction.next,
                    maxLength: 32,
                    enabled: !authFlow.isSubmitting,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9._]')),
                    ],
                    onChanged: (_) => _clearErrors(),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _emailController,
                    label: 'Email (optional)',
                    hint: 'you@domain.com',
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    maxLength: 120,
                    enabled: !authFlow.isSubmitting,
                    onChanged: (_) => _clearErrors(),
                  ),
                  const SizedBox(height: VoidSpacing.lg),
                  VoidTextField(
                    controller: _passwordController,
                    label: 'Password',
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
                    label: 'Generate keys & create account',
                    isLoading: authFlow.isSubmitting,
                    onPressed: _submit,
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
                        'Already have an account?',
                        style: VoidTypography.meta.copyWith(color: c.inkSecondary),
                      ),
                      TextButton(
                        onPressed: authFlow.isSubmitting
                            ? null
                            : () {
                                ref.read(authFlowProvider.notifier).clearError();
                                context.go('/auth/login');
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
                        child: const Text('Sign in'),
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
