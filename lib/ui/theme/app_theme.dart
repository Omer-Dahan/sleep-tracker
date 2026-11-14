import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';

class AppTheme {
  /// Transparent, edge-to-edge system bars with icon brightness matched to
  /// [brightness] so they blend into the paper/ink backgrounds on every
  /// screen, including ones without an AppBar.
  static SystemUiOverlayStyle systemOverlayStyle(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static ThemeData light() {
    final colorScheme = ColorScheme.light(
      primary: AppColorsLight.terracotta,
      secondary: AppColorsLight.pine,
      tertiary: AppColorsLight.amber,
      surface: AppColorsLight.paper,
      onSurface: AppColorsLight.ink,
    );
    return _base(colorScheme, AppColorsLight.paper, AppColorsLight.ink, AppColorsLight.cardBorder, Brightness.light);
  }

  static ThemeData dark() {
    final colorScheme = ColorScheme.dark(
      primary: AppColorsDark.terracotta,
      secondary: AppColorsDark.pine,
      tertiary: AppColorsDark.amber,
      surface: AppColorsDark.surface,
      onSurface: AppColorsDark.ink,
    );
    return _base(colorScheme, AppColorsDark.background, AppColorsDark.ink, AppColorsDark.cardBorder, Brightness.dark);
  }

  static ThemeData _base(ColorScheme colorScheme, Color scaffoldBg, Color ink, Color cardBorder, Brightness brightness) {
    final textTheme = TextTheme(
      displayLarge: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, color: ink),
      displayMedium: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, color: ink),
      headlineLarge: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, color: ink),
      headlineMedium: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w400, color: ink),
      titleLarge: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, color: ink),
      titleMedium: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, color: ink),
      bodyLarge: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w400, color: ink),
      bodyMedium: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w400, color: ink),
      labelLarge: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, color: ink),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBg,
      fontFamily: AppFonts.body,
      textTheme: textTheme,
      cardTheme: CardThemeData(
        color: colorScheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.card),
          side: BorderSide(color: cardBorder, width: 1),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        foregroundColor: ink,
        elevation: 0,
        titleTextStyle: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, fontSize: 22, color: ink),
        systemOverlayStyle: systemOverlayStyle(brightness),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colorScheme.surface,
        indicatorColor: colorScheme.primary.withValues(alpha: 0.15),
        labelTextStyle: WidgetStateProperty.all(
          TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, fontSize: 12, color: ink),
        ),
      ),
    );
  }
}
