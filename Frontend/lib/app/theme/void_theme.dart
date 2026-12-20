import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'void_colors.dart';
import 'void_typography.dart';

/// Builds VoidChat's zero-elevation, hairline-bordered Material 3 themes.
abstract final class VoidTheme {
  static ThemeData get dark => _build(VoidColors.dark, Brightness.dark);

  static ThemeData get light => _build(VoidColors.light, Brightness.light);

  static ThemeData _build(VoidColors c, Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final textTheme = VoidTypography.toTextTheme(
      primary: c.inkPrimary,
      secondary: c.inkSecondary,
    );

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: c.accent,
      onPrimary: c.accentInk,
      secondary: c.surface3,
      onSecondary: c.inkPrimary,
      error: c.destructive,
      onError: Colors.white,
      surface: c.canvas,
      onSurface: c.inkPrimary,
      surfaceContainerLowest: c.canvas,
      surfaceContainerLow: c.surface1,
      surfaceContainer: c.surface2,
      surfaceContainerHigh: c.surface3,
      surfaceContainerHighest: c.surface3,
      onSurfaceVariant: c.inkSecondary,
      outline: c.border,
      outlineVariant: c.borderStrong,
    );

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: c.canvas,
      systemNavigationBarDividerColor: c.border,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: c.canvas,
      canvasColor: c.canvas,
      cardColor: c.surface1,
      dividerColor: c.border,
      shadowColor: Colors.transparent,
      splashFactory: NoSplash.splashFactory,
      highlightColor: c.surface2.withValues(alpha: 0.6),
      hoverColor: c.surface2.withValues(alpha: 0.4),
      focusColor: c.surface3.withValues(alpha: 0.6),
      textTheme: textTheme,
      extensions: <ThemeExtension<dynamic>>[c],
      appBarTheme: AppBarTheme(
        backgroundColor: c.canvas,
        foregroundColor: c.inkPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: VoidSpacing.lg,
        titleTextStyle: VoidTypography.title.copyWith(color: c.inkPrimary),
        systemOverlayStyle: overlayStyle,
        shape: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      dividerTheme: DividerThemeData(
        color: c.border,
        thickness: 1,
        space: 1,
      ),
      iconTheme: IconThemeData(
        color: c.inkPrimary,
        size: 22,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface1,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: c.surface1,
        modalBarrierColor: c.scrim,
        elevation: 0,
        showDragHandle: false,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(VoidRadii.lg),
          ),
          side: BorderSide(color: c.border, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface1,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: VoidRadii.lgAll,
          side: BorderSide(color: c.borderStrong, width: 1),
        ),
        titleTextStyle: VoidTypography.title.copyWith(color: c.inkPrimary),
        contentTextStyle: VoidTypography.body.copyWith(color: c.inkSecondary),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.surface2,
        contentTextStyle: VoidTypography.meta.copyWith(color: c.inkPrimary),
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: VoidRadii.mdAll,
          side: BorderSide(color: c.borderStrong, width: 1),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: c.canvas,
        surfaceTintColor: Colors.transparent,
        indicatorColor: Colors.transparent,
        elevation: 0,
        height: 60,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? c.inkPrimary : c.inkMuted,
            size: 22,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return VoidTypography.micro.copyWith(
            color: selected ? c.inkPrimary : c.inkMuted,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          );
        }),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: c.canvas,
        selectedItemColor: c.inkPrimary,
        unselectedItemColor: c.inkMuted,
        elevation: 0,
        type: BottomNavigationBarType.fixed,
        selectedLabelStyle: VoidTypography.micro.copyWith(
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: VoidTypography.micro,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface2,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.md,
          vertical: VoidSpacing.md,
        ),
        hintStyle: VoidTypography.body.copyWith(color: c.inkMuted),
        labelStyle: VoidTypography.meta.copyWith(color: c.inkSecondary),
        errorStyle: VoidTypography.micro.copyWith(color: c.destructive),
        border: OutlineInputBorder(
          borderRadius: VoidRadii.mdAll,
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: VoidRadii.mdAll,
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: VoidRadii.mdAll,
          borderSide: BorderSide(color: c.borderStrong, width: 1),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: VoidRadii.mdAll,
          borderSide: BorderSide(color: c.destructive, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: VoidRadii.mdAll,
          borderSide: BorderSide(color: c.destructive, width: 1),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: VoidSpacing.lg,
          vertical: VoidSpacing.xs,
        ),
        iconColor: c.inkSecondary,
        titleTextStyle: VoidTypography.body.copyWith(
          color: c.inkPrimary,
          fontWeight: FontWeight.w500,
        ),
        subtitleTextStyle: VoidTypography.meta.copyWith(
          color: c.inkSecondary,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.inkPrimary,
        linearTrackColor: c.surface3,
        circularTrackColor: c.surface3,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: c.accent,
        foregroundColor: c.accentInk,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: const CircleBorder(),
      ),
    );
  }
}
