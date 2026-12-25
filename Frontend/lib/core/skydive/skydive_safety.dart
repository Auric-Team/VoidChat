import 'skydive_protocol.dart';

enum SkydiveSafetyVerdictKind { allow, confirm, block }

class SkydiveSafetyVerdict {
  const SkydiveSafetyVerdict({
    required this.kind,
    required this.risk,
    required this.reason,
  });

  final SkydiveSafetyVerdictKind kind;
  final double risk;
  final String reason;
}

/// Deterministic, non-LLM client-side safety gate.
///
/// Runs BEFORE every mutating action regardless of whether Engine 1 (Open Skydive
/// Brain) or Engine 2 (Standalone BYOK) marked it safe, defending against prompt
/// injection from untrusted chat messages or screen text.
class SkydiveClientSafetyGate {
  SkydiveClientSafetyGate({
    this.maxStepsPerTask = 25,
    this.maxIdenticalRepeats = 3,
  });

  final int maxStepsPerTask;
  final int maxIdenticalRepeats;

  int _stepCount = 0;
  String? _lastSignature;
  int _repeatCount = 0;

  static final RegExp _hardBlockTargets = RegExp(
    r'\b(factory\s*reset|erase\s*all\s*data|device\s*admin|accessibility\s*settings|'
    r'package\s*installer|uninstall\s*app|install\s*unknown|recovery\s*key|'
    r'rm\s+-rf|format\s+sd)\b',
    caseSensitive: false,
  );

  static final RegExp _confirmTargets = RegExp(
    r'\b(send|post|publish|share|delete|remove|trash|block|unfollow|'
    r'sign\s*out|log\s*out|wipe|pay|purchase|buy\s*now|checkout|transfer|'
    r'confirm\s*order|submit\s*payment|place\s*order)\b',
    caseSensitive: false,
  );

  static final RegExp _financialPackages = RegExp(
    r'(bank|wallet|paypal|venmo|cashapp|stripe|binance|coinbase|metamask|pay)',
    caseSensitive: false,
  );

  void resetTask() {
    _stepCount = 0;
    _lastSignature = null;
    _repeatCount = 0;
  }

  /// Evaluates a parsed command against deterministic safety rules.
  SkydiveSafetyVerdict evaluate({
    required ParsedSkydiveCommand command,
    required SkydiveMode mode,
    required bool confirmationsEnabled,
    required bool confirmEveryAction,
    String? targetElementLabel,
    String? frontmostApp,
    String? frontmostPackage,
    String? currentVoidChatRoute,
  }) {
    // 1. Privacy route lock: never inspect or act on E2EE recovery or login routes.
    if (currentVoidChatRoute != null &&
        (currentVoidChatRoute.startsWith('/auth/recovery') ||
            currentVoidChatRoute.startsWith('/auth/login'))) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.block,
        risk: 1.0,
        reason: 'Protected authentication / recovery key screen',
      );
    }

    // 2. Non-mutating commands (draw, say, done, wait) are never dangerous inputs.
    if (!command.isMutatingAction) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.allow,
        risk: 0.05,
        reason: 'Non-mutating action',
      );
    }

    // 3. Guide mode NEVER executes mutating inputs.
    if (mode == SkydiveMode.guide) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.block,
        risk: 0.9,
        reason: 'Guide mode explains and draws only — never posts input',
      );
    }

    // 4. Dry-run previews safely without posting input.
    if (mode == SkydiveMode.dryRun) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.allow,
        risk: 0.0,
        reason: 'Dry-run simulation (no real input posted)',
      );
    }

    // 5. Hard step cap and stuck-loop breaker.
    _stepCount += 1;
    if (_stepCount > maxStepsPerTask) {
      return SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.block,
        risk: 1.0,
        reason: 'Task reached safety step limit ($maxStepsPerTask steps)',
      );
    }

    final signature = '${command.verb}|${command.rawLine}|${targetElementLabel ?? ""}';
    if (signature == _lastSignature) {
      _repeatCount += 1;
      if (_repeatCount >= maxIdenticalRepeats) {
        return const SkydiveSafetyVerdict(
          kind: SkydiveSafetyVerdictKind.block,
          risk: 0.95,
          reason: 'Stopped stuck loop (same action repeated 3 times)',
        );
      }
    } else {
      _lastSignature = signature;
      _repeatCount = 1;
    }

    final combinedContext = [
      command.rawLine,
      command.text ?? '',
      command.app ?? '',
      targetElementLabel ?? '',
      frontmostApp ?? '',
    ].join(' ');

    // 6. Hard-blocked system/security targets (cannot be overridden).
    if (_hardBlockTargets.hasMatch(combinedContext) ||
        (frontmostPackage != null &&
            frontmostPackage.contains('packageinstaller'))) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.block,
        risk: 1.0,
        reason: 'Blocked protected system or security action',
      );
    }

    // 7. Confirm-every-action mode overrides relaxed confirmation settings.
    if (confirmEveryAction) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.confirm,
        risk: 0.5,
        reason: 'Confirm-every-action is enabled',
      );
    }

    // 8. Financial / irreversible / outbound communication actions require confirmation.
    if (frontmostPackage != null && _financialPackages.hasMatch(frontmostPackage)) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.confirm,
        risk: 0.92,
        reason: 'Financial or payment app interaction requires approval',
      );
    }

    if (confirmationsEnabled && _confirmTargets.hasMatch(combinedContext)) {
      return const SkydiveSafetyVerdict(
        kind: SkydiveSafetyVerdictKind.confirm,
        risk: 0.8,
        reason: 'Irreversible or outbound action requires approval',
      );
    }

    return const SkydiveSafetyVerdict(
      kind: SkydiveSafetyVerdictKind.allow,
      risk: 0.15,
      reason: 'Low-risk UI action',
    );
  }
}
