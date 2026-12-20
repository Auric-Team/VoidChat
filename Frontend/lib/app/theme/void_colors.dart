import 'package:flutter/material.dart';

/// Monochrome design tokens for VoidChat.
///
/// Functional accents are intentionally restricted to [online] and
/// [destructive]. All structural hierarchy comes from surface contrast,
/// 1px hairlines, and typographic weight.
@immutable
class VoidColors extends ThemeExtension<VoidColors> {
  const VoidColors({
    required this.canvas,
    required this.surface1,
    required this.surface2,
    required this.surface3,
    required this.border,
    required this.borderStrong,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.inkInverse,
    required this.bubbleOutgoing,
    required this.bubbleOutgoingInk,
    required this.bubbleOutgoingMeta,
    required this.bubbleIncoming,
    required this.bubbleIncomingInk,
    required this.bubbleIncomingMeta,
    required this.accent,
    required this.accentInk,
    required this.online,
    required this.destructive,
    required this.destructiveSurface,
    required this.unreadBadge,
    required this.unreadBadgeInk,
    required this.scrim,
  });

  final Color canvas;
  final Color surface1;
  final Color surface2;
  final Color surface3;
  final Color border;
  final Color borderStrong;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color inkInverse;
  final Color bubbleOutgoing;
  final Color bubbleOutgoingInk;
  final Color bubbleOutgoingMeta;
  final Color bubbleIncoming;
  final Color bubbleIncomingInk;
  final Color bubbleIncomingMeta;
  final Color accent;
  final Color accentInk;
  final Color online;
  final Color destructive;
  final Color destructiveSurface;
  final Color unreadBadge;
  final Color unreadBadgeInk;
  final Color scrim;

  /// True OLED dark-first neutral monochrome palette.
  static const VoidColors dark = VoidColors(
    canvas: Color(0xFF000000),
    surface1: Color(0xFF0C0C0C),
    surface2: Color(0xFF161616),
    surface3: Color(0xFF202020),
    border: Color(0xFF1F1F1F),
    borderStrong: Color(0xFF333333),
    inkPrimary: Color(0xFFF5F5F5),
    inkSecondary: Color(0xFF8E8E93),
    inkMuted: Color(0xFF555555),
    inkInverse: Color(0xFF0A0A0A),
    bubbleOutgoing: Color(0xFFEDEDED),
    bubbleOutgoingInk: Color(0xFF0A0A0A),
    bubbleOutgoingMeta: Color(0xFF525252),
    bubbleIncoming: Color(0xFF161616),
    bubbleIncomingInk: Color(0xFFF5F5F5),
    bubbleIncomingMeta: Color(0xFF8E8E93),
    accent: Color(0xFFF5F5F5),
    accentInk: Color(0xFF0A0A0A),
    online: Color(0xFF22C55E),
    destructive: Color(0xFFEF4444),
    destructiveSurface: Color(0xFF1F0E0E),
    unreadBadge: Color(0xFFFFFFFF),
    unreadBadgeInk: Color(0xFF0A0A0A),
    scrim: Color(0xB3000000),
  );

  /// Clean high-contrast light monochrome palette.
  static const VoidColors light = VoidColors(
    canvas: Color(0xFFFFFFFF),
    surface1: Color(0xFFF6F6F6),
    surface2: Color(0xFFEEEEEE),
    surface3: Color(0xFFE4E4E4),
    border: Color(0xFFEAEAEA),
    borderStrong: Color(0xFFCFCFCF),
    inkPrimary: Color(0xFF0A0A0A),
    inkSecondary: Color(0xFF636366),
    inkMuted: Color(0xFF98989D),
    inkInverse: Color(0xFFFFFFFF),
    bubbleOutgoing: Color(0xFF0A0A0A),
    bubbleOutgoingInk: Color(0xFFFFFFFF),
    bubbleOutgoingMeta: Color(0xFFA3A3A3),
    bubbleIncoming: Color(0xFFF2F2F2),
    bubbleIncomingInk: Color(0xFF0A0A0A),
    bubbleIncomingMeta: Color(0xFF636366),
    accent: Color(0xFF0A0A0A),
    accentInk: Color(0xFFFFFFFF),
    online: Color(0xFF16A34A),
    destructive: Color(0xFFDC2626),
    destructiveSurface: Color(0xFFFEF2F2),
    unreadBadge: Color(0xFF0A0A0A),
    unreadBadgeInk: Color(0xFFFFFFFF),
    scrim: Color(0x66000000),
  );

  static VoidColors of(BuildContext context) {
    final extension = Theme.of(context).extension<VoidColors>();
    assert(extension != null, 'VoidColors ThemeExtension is missing from ThemeData.');
    return extension ?? dark;
  }

  @override
  VoidColors copyWith({
    Color? canvas,
    Color? surface1,
    Color? surface2,
    Color? surface3,
    Color? border,
    Color? borderStrong,
    Color? inkPrimary,
    Color? inkSecondary,
    Color? inkMuted,
    Color? inkInverse,
    Color? bubbleOutgoing,
    Color? bubbleOutgoingInk,
    Color? bubbleOutgoingMeta,
    Color? bubbleIncoming,
    Color? bubbleIncomingInk,
    Color? bubbleIncomingMeta,
    Color? accent,
    Color? accentInk,
    Color? online,
    Color? destructive,
    Color? destructiveSurface,
    Color? unreadBadge,
    Color? unreadBadgeInk,
    Color? scrim,
  }) {
    return VoidColors(
      canvas: canvas ?? this.canvas,
      surface1: surface1 ?? this.surface1,
      surface2: surface2 ?? this.surface2,
      surface3: surface3 ?? this.surface3,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      inkPrimary: inkPrimary ?? this.inkPrimary,
      inkSecondary: inkSecondary ?? this.inkSecondary,
      inkMuted: inkMuted ?? this.inkMuted,
      inkInverse: inkInverse ?? this.inkInverse,
      bubbleOutgoing: bubbleOutgoing ?? this.bubbleOutgoing,
      bubbleOutgoingInk: bubbleOutgoingInk ?? this.bubbleOutgoingInk,
      bubbleOutgoingMeta: bubbleOutgoingMeta ?? this.bubbleOutgoingMeta,
      bubbleIncoming: bubbleIncoming ?? this.bubbleIncoming,
      bubbleIncomingInk: bubbleIncomingInk ?? this.bubbleIncomingInk,
      bubbleIncomingMeta: bubbleIncomingMeta ?? this.bubbleIncomingMeta,
      accent: accent ?? this.accent,
      accentInk: accentInk ?? this.accentInk,
      online: online ?? this.online,
      destructive: destructive ?? this.destructive,
      destructiveSurface: destructiveSurface ?? this.destructiveSurface,
      unreadBadge: unreadBadge ?? this.unreadBadge,
      unreadBadgeInk: unreadBadgeInk ?? this.unreadBadgeInk,
      scrim: scrim ?? this.scrim,
    );
  }

  @override
  VoidColors lerp(covariant ThemeExtension<VoidColors>? other, double t) {
    if (other is! VoidColors) return this;
    return VoidColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface1: Color.lerp(surface1, other.surface1, t)!,
      surface2: Color.lerp(surface2, other.surface2, t)!,
      surface3: Color.lerp(surface3, other.surface3, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      inkPrimary: Color.lerp(inkPrimary, other.inkPrimary, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      inkInverse: Color.lerp(inkInverse, other.inkInverse, t)!,
      bubbleOutgoing: Color.lerp(bubbleOutgoing, other.bubbleOutgoing, t)!,
      bubbleOutgoingInk: Color.lerp(bubbleOutgoingInk, other.bubbleOutgoingInk, t)!,
      bubbleOutgoingMeta: Color.lerp(bubbleOutgoingMeta, other.bubbleOutgoingMeta, t)!,
      bubbleIncoming: Color.lerp(bubbleIncoming, other.bubbleIncoming, t)!,
      bubbleIncomingInk: Color.lerp(bubbleIncomingInk, other.bubbleIncomingInk, t)!,
      bubbleIncomingMeta: Color.lerp(bubbleIncomingMeta, other.bubbleIncomingMeta, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentInk: Color.lerp(accentInk, other.accentInk, t)!,
      online: Color.lerp(online, other.online, t)!,
      destructive: Color.lerp(destructive, other.destructive, t)!,
      destructiveSurface: Color.lerp(destructiveSurface, other.destructiveSurface, t)!,
      unreadBadge: Color.lerp(unreadBadge, other.unreadBadge, t)!,
      unreadBadgeInk: Color.lerp(unreadBadgeInk, other.unreadBadgeInk, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}
