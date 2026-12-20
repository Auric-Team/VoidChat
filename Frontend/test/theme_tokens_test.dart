import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/theme/void_colors.dart';
import 'package:voidchat/app/theme/void_theme.dart';

void main() {
  test('VoidColors enforces monochrome OLED dark and clean light surfaces', () {
    expect(VoidColors.dark.canvas, equals(const Color(0xFF000000)));
    expect(VoidColors.dark.surface1, equals(const Color(0xFF0C0C0C)));
    expect(VoidColors.dark.surface2, equals(const Color(0xFF161616)));
    expect(VoidColors.dark.border, equals(const Color(0xFF1F1F1F)));

    expect(VoidColors.light.canvas, equals(const Color(0xFFFFFFFF)));
    expect(VoidColors.light.surface1, equals(const Color(0xFFF6F6F6)));
    expect(VoidColors.light.border, equals(const Color(0xFFEAEAEA)));

    final mid = VoidColors.dark.lerp(VoidColors.light, 0.5);
    expect(mid.canvas, isNot(equals(VoidColors.dark.canvas)));
    expect(mid.canvas, isNot(equals(VoidColors.light.canvas)));
  });

  test('VoidTheme registers VoidColors and zero elevation chrome', () {
    final dark = VoidTheme.dark;
    final light = VoidTheme.light;

    expect(dark.useMaterial3, isTrue);
    expect(light.useMaterial3, isTrue);
    expect(dark.extension<VoidColors>(), isNotNull);
    expect(light.extension<VoidColors>(), isNotNull);
    expect(dark.appBarTheme.elevation, equals(0));
    expect(dark.navigationBarTheme.elevation, equals(0));
    expect(light.appBarTheme.elevation, equals(0));
    expect(dark.shadowColor, equals(Colors.transparent));
  });
}
