import 'package:flutter/material.dart';

/// Colors and text styles for the glass UI.
class AppColors {
  static const background = Color(0xFF07080F);
  static const accent = Color(0xFF7C5CFF); // violet
  static const accent2 = Color(0xFF00D1FF); // cyan
  static const hot = Color(0xFFFF4D8D); // highlights / multi-kills
  static const gold = Color(0xFFFFC94D); // headshots
  static const glassFill = Color(0x1AFFFFFF);
  static const glassBorder = Color(0x33FFFFFF);
  static const textMuted = Color(0xB3FFFFFF);
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: Brightness.dark,
    surface: const Color(0xFF10121C),
  ).copyWith(primary: AppColors.accent, secondary: AppColors.accent2);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    visualDensity: VisualDensity.compact,
    fontFamily: 'Segoe UI',
    dividerColor: AppColors.glassBorder,
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: const Color(0xEE151826), borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      waitDuration: const Duration(milliseconds: 400),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0x14FFFFFF),
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.2),
      ),
    ),
    sliderTheme: const SliderThemeData(trackHeight: 3, showValueIndicator: ShowValueIndicator.onDrag),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xF0141724),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
  );
}
