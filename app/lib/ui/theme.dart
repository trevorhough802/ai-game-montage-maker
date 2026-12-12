import 'package:flutter/material.dart';

/// Design tokens. Every color, radius, spacing step and text style the UI uses
/// comes from here, so the whole app stays visually consistent.
class AppColors {
  // Canvas
  static const background = Color(0xFF0A0B10);
  static const backgroundRaised = Color(0xFF12141B);

  // One accent for interactive things, a few semantic colors for content.
  static const accent = Color(0xFF6E8BFF); // periwinkle blue
  static const accentDeep = Color(0xFF4F6BF0);
  static const accent2 = Color(0xFF4CC9F0); // info / secondary data
  static const hot = Color(0xFFFF5C7A); // big plays, multi-kills
  static const gold = Color(0xFFFFC857); // headshots, warnings
  static const green = Color(0xFF4ADE80); // success
  static const red = Color(0xFFFF6B6B); // errors, destructive

  // Text (white at decreasing opacity reads better on glass than grays).
  static const text = Color(0xF2FFFFFF);
  static const textMuted = Color(0x99FFFFFF);
  static const textFaint = Color(0x5CFFFFFF);

  // Materials
  static const glassFill = Color(0x0FFFFFFF);
  static const glassBorder = Color(0x1FFFFFFF);
  static const separator = Color(0x14FFFFFF);
  static const fill = Color(0x0FFFFFFF); // controls at rest
  static const fillHover = Color(0x1AFFFFFF);
  static const fillPressed = Color(0x26FFFFFF);
}

/// 4-point spacing scale.
class Space {
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const huge = 48.0;
}

/// Corner radii. Surfaces use continuous (superellipse) corners.
class Radii {
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 22.0;
  static const pill = 999.0;
}

/// Type scale (Inter, bundled). Tight tracking at large sizes, slightly open
/// at small sizes, like well-set UI type.
class AppText {
  static const _f = 'Inter';
  static const display = TextStyle(fontFamily: _f, fontSize: 40, height: 1.1, fontWeight: FontWeight.w700, letterSpacing: -1.2, color: AppColors.text);
  static const title1 = TextStyle(fontFamily: _f, fontSize: 22, height: 1.25, fontWeight: FontWeight.w600, letterSpacing: -0.45, color: AppColors.text);
  static const title2 = TextStyle(fontFamily: _f, fontSize: 17, height: 1.3, fontWeight: FontWeight.w600, letterSpacing: -0.25, color: AppColors.text);
  static const headline = TextStyle(fontFamily: _f, fontSize: 14, height: 1.35, fontWeight: FontWeight.w600, letterSpacing: -0.1, color: AppColors.text);
  static const body = TextStyle(fontFamily: _f, fontSize: 14, height: 1.45, fontWeight: FontWeight.w400, letterSpacing: -0.1, color: AppColors.text);
  static const callout = TextStyle(fontFamily: _f, fontSize: 13, height: 1.4, fontWeight: FontWeight.w400, letterSpacing: -0.05, color: AppColors.text);
  static const footnote = TextStyle(fontFamily: _f, fontSize: 12, height: 1.35, fontWeight: FontWeight.w400, color: AppColors.textMuted);
  static const caption = TextStyle(fontFamily: _f, fontSize: 11, height: 1.3, fontWeight: FontWeight.w500, letterSpacing: 0.1, color: AppColors.textMuted);
  static const label = TextStyle(fontFamily: _f, fontSize: 11, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: AppColors.textFaint);
  static const mono = TextStyle(fontFamily: _f, fontSize: 12, fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()], color: AppColors.text);
}

OutlinedBorder continuous(double r) => RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(r));

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: Brightness.dark,
    surface: AppColors.backgroundRaised,
  ).copyWith(
    primary: AppColors.accent,
    onPrimary: Colors.white,
    secondary: AppColors.accent2,
    error: AppColors.red,
    outline: AppColors.glassBorder,
    outlineVariant: AppColors.separator,
    surfaceContainerHighest: const Color(0xFF1B1E27),
  );

  final textTheme = const TextTheme(
    displaySmall: AppText.display,
    headlineSmall: AppText.title1,
    titleLarge: AppText.title1,
    titleMedium: AppText.title2,
    titleSmall: AppText.headline,
    bodyLarge: AppText.body,
    bodyMedium: AppText.callout,
    bodySmall: AppText.footnote,
    labelLarge: TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: -0.05),
    labelMedium: AppText.caption,
    labelSmall: AppText.caption,
  );

  final controlShape = WidgetStatePropertyAll<OutlinedBorder>(
    RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.sm + 2)),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: 'Inter',
    textTheme: textTheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: AppColors.backgroundRaised,
    visualDensity: VisualDensity.compact,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: AppColors.fillHover,
    focusColor: AppColors.accent.withValues(alpha: 0.25),
    dividerColor: AppColors.separator,
    dividerTheme: const DividerThemeData(color: AppColors.separator, thickness: 1, space: 1),
    iconTheme: const IconThemeData(color: AppColors.text, size: 18),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
    }),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(3),
      thumbColor: WidgetStatePropertyAll(Colors.white.withValues(alpha: 0.18)),
      crossAxisMargin: 2,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: ShapeDecoration(
        color: const Color(0xF21C1F29),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.sm),
          side: const BorderSide(color: AppColors.glassBorder, width: 0.5),
        ),
        shadows: const [BoxShadow(color: Color(0x66000000), blurRadius: 16, offset: Offset(0, 6))],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      textStyle: AppText.footnote.copyWith(color: AppColors.text),
      waitDuration: const Duration(milliseconds: 500),
      preferBelow: true,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        iconSize: const WidgetStatePropertyAll(18),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
        minimumSize: const WidgetStatePropertyAll(Size(34, 34)),
        shape: controlShape,
        foregroundColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.disabled)) return AppColors.textFaint;
          if (s.contains(WidgetState.selected)) return AppColors.accent;
          return AppColors.text;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return AppColors.accent.withValues(alpha: 0.16);
          if (s.contains(WidgetState.pressed)) return AppColors.fillPressed;
          if (s.contains(WidgetState.hovered)) return AppColors.fillHover;
          return Colors.transparent;
        }),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        shape: controlShape,
        foregroundColor: const WidgetStatePropertyAll(AppColors.accent),
        textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w600)),
        overlayColor: const WidgetStatePropertyAll(AppColors.fillHover),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        side: const WidgetStatePropertyAll(BorderSide.none),
        shape: controlShape,
        textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: 'Inter', fontSize: 12, fontWeight: FontWeight.w600)),
        backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? Colors.white.withValues(alpha: 0.16) : AppColors.fill),
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? AppColors.text : AppColors.textMuted),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? AppColors.accent : Colors.white.withValues(alpha: 0.16)),
      thumbIcon: const WidgetStatePropertyAll(Icon(null)),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(5)),
      side: const BorderSide(color: AppColors.textFaint, width: 1.2),
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? AppColors.accent : Colors.transparent),
      checkColor: const WidgetStatePropertyAll(Colors.white),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: AppColors.accent,
      inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
      thumbColor: Colors.white,
      overlayColor: Colors.transparent,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8, elevation: 3, pressedElevation: 5),
      trackShape: const RoundedRectSliderTrackShape(),
      tickMarkShape: SliderTickMarkShape.noTickMark,
      showValueIndicator: ShowValueIndicator.onDrag,
      valueIndicatorColor: const Color(0xF21C1F29),
      valueIndicatorTextStyle: AppText.footnote.copyWith(color: AppColors.text),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: Colors.white.withValues(alpha: 0.1),
      circularTrackColor: Colors.white.withValues(alpha: 0.08),
      strokeCap: StrokeCap.round,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.fill,
      hoverColor: AppColors.fillHover,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      labelStyle: AppText.callout.copyWith(color: AppColors.textMuted),
      floatingLabelStyle: AppText.caption.copyWith(color: AppColors.textMuted),
      hintStyle: AppText.callout.copyWith(color: AppColors.textFaint),
      suffixStyle: AppText.footnote,
      prefixIconColor: AppColors.textMuted,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.sm + 2),
        borderSide: const BorderSide(color: AppColors.separator, width: 0.8),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.sm + 2),
        borderSide: const BorderSide(color: AppColors.separator, width: 0.8),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.sm + 2),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: const WidgetStatePropertyAll(Color(0xF51A1D26)),
        shape: WidgetStatePropertyAll(RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.md))),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: const Color(0xF51A1D26),
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Radii.md),
        side: const BorderSide(color: AppColors.glassBorder, width: 0.5),
      ),
      textStyle: AppText.callout,
    ),
    listTileTheme: ListTileThemeData(
      dense: true,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.sm + 2)),
      selectedTileColor: AppColors.accent.withValues(alpha: 0.14),
      selectedColor: AppColors.text,
      iconColor: AppColors.textMuted,
      titleTextStyle: AppText.callout.copyWith(fontWeight: FontWeight.w500),
      subtitleTextStyle: AppText.caption,
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm),
      horizontalTitleGap: Space.md,
      minLeadingWidth: 0,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.fill,
      side: BorderSide.none,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.sm)),
      labelStyle: AppText.footnote.copyWith(color: AppColors.text, fontWeight: FontWeight.w500),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xF0161921),
      elevation: 0,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Radii.xl),
        side: const BorderSide(color: AppColors.glassBorder, width: 0.5),
      ),
      titleTextStyle: AppText.title2,
      contentTextStyle: AppText.callout,
      barrierColor: Colors.black.withValues(alpha: 0.45),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xF21C1F29),
      contentTextStyle: AppText.callout,
      elevation: 0,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Radii.lg),
        side: const BorderSide(color: AppColors.glassBorder, width: 0.5),
      ),
      actionTextColor: AppColors.accent,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.black.withValues(alpha: 0.35),
      indicatorColor: AppColors.accent.withValues(alpha: 0.18),
      indicatorShape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.md)),
      labelTextStyle: const WidgetStatePropertyAll(AppText.caption),
      height: 64,
    ),
    tabBarTheme: const TabBarThemeData(dividerColor: Colors.transparent),
  );
}
