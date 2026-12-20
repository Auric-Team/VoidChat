import 'package:flutter/material.dart';

/// Strict 5-step typographic scale with tight display tracking and tabular
/// numerals for timestamps, badges, and key fingerprints.
abstract final class VoidTypography {
  static const List<FontFeature> _tabular = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  /// Step 1: Large screen headings and brand marks.
  static const TextStyle display = TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w600,
    height: 1.15,
    letterSpacing: -0.8,
  );

  /// Step 2: App bar titles, section headers, and conversation names.
  static const TextStyle title = TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.w600,
    height: 1.25,
    letterSpacing: -0.35,
  );

  /// Step 3: Primary message body, list rows, and form inputs.
  static const TextStyle body = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w400,
    height: 1.40,
    letterSpacing: -0.1,
  );

  /// Step 4: Timestamps, secondary previews, metadata, and button labels.
  static const TextStyle meta = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 1.30,
    letterSpacing: 0.0,
    fontFeatures: _tabular,
  );

  /// Step 5: Unread counts, date separators, tab labels, and status tags.
  static const TextStyle micro = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    height: 1.20,
    letterSpacing: 0.2,
    fontFeatures: _tabular,
  );

  /// Monospace utility for recovery keys and E2EE identity fingerprints.
  static const TextStyle mono = TextStyle(
    fontFamily: 'monospace',
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 1.45,
    letterSpacing: 0.6,
    fontFeatures: _tabular,
  );

  static TextTheme toTextTheme({
    required Color primary,
    required Color secondary,
  }) {
    return TextTheme(
      displaySmall: display.copyWith(color: primary),
      headlineSmall: display.copyWith(color: primary),
      titleLarge: title.copyWith(color: primary),
      titleMedium: body.copyWith(fontWeight: FontWeight.w600, color: primary),
      titleSmall: meta.copyWith(fontWeight: FontWeight.w600, color: primary),
      bodyLarge: body.copyWith(color: primary),
      bodyMedium: body.copyWith(color: primary),
      bodySmall: meta.copyWith(color: secondary),
      labelLarge: meta.copyWith(fontWeight: FontWeight.w600, color: primary),
      labelMedium: meta.copyWith(color: secondary),
      labelSmall: micro.copyWith(color: secondary),
    );
  }
}

/// 4px baseline spacing grid.
abstract final class VoidSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
}

/// Restrained corner radius scale.
abstract final class VoidRadii {
  static const double xs = 6;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double bubble = 18;
  static const double bubbleTight = 6;
  static const double pill = 999;

  static const BorderRadius smAll = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius mdAll = BorderRadius.all(Radius.circular(md));
  static const BorderRadius lgAll = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius pillAll = BorderRadius.all(Radius.circular(pill));
}
