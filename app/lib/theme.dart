/// The azsw.dev look: Jost, warm paper and ink, a signal red, square
/// corners. Light: ink on paper; dark: paper on warm black, the red lifted
/// so it reads on it. Colours are the site's own (`style.css`).
library;

import 'package:flutter/material.dart';

class AzColors {
  // The site's palette.
  static const red = Color(0xFFC92D17);
  static const redDark = Color(0xFFFF765C); // the accent on dark ground
  static const redDeep = Color(0xFF8F1F0F); // over the last entry limit
  static const redTint = Color(0xFFF3DDD0);
  static const redTintDark = Color(0xFF3A1F18);
  static const ochre = Color(0xFFF0B323);
  static const blue = Color(0xFF2B4C9B);
  static const green = Color(0xFF1F6B4F);
  static const greenDark = Color(0xFF4FAE87);

  static const ink = Color(0xFF15120F);
  static const white = Color(0xFFFFFDF6);

  static const paper = Color(0xFFF4EFE2);
  static const shade = Color(0xFFE6DFCB);
  static const line = Color(0xFFB9B09A);
  static const mutedLight = Color(0xFF6B6457);

  static const paperDark = Color(0xFF1B1814);
  static const surfaceDark = Color(0xFF24201B);
  static const shadeDark = Color(0xFF36302A);
  static const lineDark = Color(0xFF5D5548);
  static const inkDark = Color(0xFFF4EFE2);
  static const mutedDark = Color(0xFFA89F8F);

  // Month-limit traffic light, tuned to the two grounds.
  static const okDark = greenDark;
  static const warnDark = ochre;
  static const overDark = redDark;
  static const okLight = green;
  static const warnLight = Color(0xFFA87606); // ochre darkened to read on paper
  static const overLight = red;
}

/// Corner radii: the site's panels and buttons are square; the app keeps a
/// small radius on surfaces so stacked cards still read as separate.
class AzShape {
  static const double surface = 4;
  static const double control = 2;
}

/// Where the month's expenses stand against Monatslimit 1 and 2.
enum LimitLevel { ok, warn, over }

Color limitColor(BuildContext context, LimitLevel level) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (level) {
    LimitLevel.ok => dark ? AzColors.okDark : AzColors.okLight,
    LimitLevel.warn => dark ? AzColors.warnDark : AzColors.warnLight,
    LimitLevel.over => dark ? AzColors.overDark : AzColors.overLight,
  };
}

IconData limitIcon(LimitLevel level) => switch (level) {
      LimitLevel.ok => Icons.check_circle_outline,
      LimitLevel.warn => Icons.warning_amber_rounded,
      LimitLevel.over => Icons.error_outline,
    };

const String azFont = 'Jost';

/// Digits of equal width everywhere, so amounts line up in every list and
/// table (Jost's default digits are proportional). Text is a step heavier
/// than Material's defaults: Jost 400 reads lighter than Inter did.
TextTheme _tabular(TextTheme t) {
  TextStyle? f(TextStyle? s) => s?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
  return t.copyWith(
    displayLarge: f(t.displayLarge),
    displayMedium: f(t.displayMedium),
    displaySmall: f(t.displaySmall),
    headlineLarge: f(t.headlineLarge)?.copyWith(fontWeight: FontWeight.w900),
    headlineMedium: f(t.headlineMedium)?.copyWith(fontWeight: FontWeight.w900),
    headlineSmall: f(t.headlineSmall)?.copyWith(fontWeight: FontWeight.w700),
    titleLarge: f(t.titleLarge)?.copyWith(fontWeight: FontWeight.w700),
    titleMedium: f(t.titleMedium)?.copyWith(fontWeight: FontWeight.w600),
    titleSmall: f(t.titleSmall)?.copyWith(fontWeight: FontWeight.w600),
    bodyLarge: f(t.bodyLarge)?.copyWith(fontWeight: FontWeight.w500),
    bodyMedium: f(t.bodyMedium)?.copyWith(fontWeight: FontWeight.w500),
    bodySmall: f(t.bodySmall)?.copyWith(fontWeight: FontWeight.w500),
    labelLarge: f(t.labelLarge)?.copyWith(fontWeight: FontWeight.w700),
    labelMedium: f(t.labelMedium)?.copyWith(fontWeight: FontWeight.w600),
    labelSmall: f(t.labelSmall)?.copyWith(fontWeight: FontWeight.w600),
  );
}

ThemeData azTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final accent = dark ? AzColors.redDark : AzColors.red;
  final ground = dark ? AzColors.paperDark : AzColors.paper;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: accent,
    // The site puts ink on its light red in the dark theme, white on red in the light one.
    onPrimary: dark ? AzColors.ink : AzColors.white,
    primaryContainer: dark ? AzColors.redTintDark : AzColors.redTint,
    onPrimaryContainer: dark ? AzColors.redDark : AzColors.redDeep,
    secondary: dark ? AzColors.inkDark : AzColors.ink,
    onSecondary: dark ? AzColors.ink : AzColors.paper,
    secondaryContainer: dark ? AzColors.shadeDark : AzColors.shade,
    onSecondaryContainer: dark ? AzColors.inkDark : AzColors.ink,
    tertiary: dark ? AzColors.greenDark : AzColors.green,
    onTertiary: dark ? AzColors.ink : AzColors.white,
    error: dark ? AzColors.redDark : AzColors.redDeep,
    onError: dark ? AzColors.ink : AzColors.white,
    surface: dark ? AzColors.surfaceDark : AzColors.white,
    onSurface: dark ? AzColors.inkDark : AzColors.ink,
    onSurfaceVariant: dark ? AzColors.mutedDark : AzColors.mutedLight,
    surfaceContainerHighest: dark ? AzColors.shadeDark : AzColors.shade,
    surfaceContainerLow: dark ? const Color(0xFF201C18) : const Color(0xFFF8F4EA),
    outline: dark ? AzColors.lineDark : AzColors.line,
    outlineVariant: dark ? AzColors.shadeDark : AzColors.shade,
    shadow: Colors.black,
    scrim: Colors.black,
    inverseSurface: dark ? AzColors.inkDark : AzColors.ink,
    onInverseSurface: dark ? AzColors.ink : AzColors.paper,
    inversePrimary: dark ? AzColors.red : AzColors.redDark,
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true, fontFamily: azFont);
  RoundedRectangleBorder box(double r, {BorderSide side = BorderSide.none}) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(r), side: side);
  final buttonShape = WidgetStatePropertyAll<OutlinedBorder>(box(AzShape.control));
  const buttonText = WidgetStatePropertyAll(TextStyle(fontFamily: azFont, fontWeight: FontWeight.w700, fontSize: 15));
  return base.copyWith(
    scaffoldBackgroundColor: ground,
    appBarTheme: AppBarTheme(
      backgroundColor: ground,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      // The site's headings: Jost at its heaviest.
      titleTextStyle: TextStyle(fontFamily: azFont, fontSize: 22, fontWeight: FontWeight.w900, color: scheme.onSurface, fontFeatures: const [FontFeature.tabularFigures()]),
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      elevation: 0,
      shape: box(AzShape.surface, side: BorderSide(color: scheme.outlineVariant)),
      margin: EdgeInsets.zero,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: scheme.surface,
      side: BorderSide(color: scheme.outline),
      shape: box(AzShape.control),
      labelStyle: TextStyle(fontFamily: azFont, color: scheme.onSurface, fontWeight: FontWeight.w500),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: box(AzShape.control),
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontFamily: azFont, fontSize: 12, fontWeight: FontWeight.w500)),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      // The site's red "mail" square: flat, no shadow.
      shape: box(AzShape.control),
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      extendedTextStyle: const TextStyle(fontFamily: azFont, fontWeight: FontWeight.w700, fontSize: 15),
    ),
    filledButtonTheme: FilledButtonThemeData(style: ButtonStyle(shape: buttonShape, textStyle: buttonText)),
    elevatedButtonTheme: ElevatedButtonThemeData(style: ButtonStyle(shape: buttonShape, textStyle: buttonText)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: ButtonStyle(shape: buttonShape, textStyle: buttonText)),
    textButtonTheme: TextButtonThemeData(style: ButtonStyle(shape: buttonShape, textStyle: buttonText)),
    segmentedButtonTheme: SegmentedButtonThemeData(style: ButtonStyle(shape: buttonShape)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(AzShape.control), borderSide: BorderSide(color: scheme.outline)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AzShape.control), borderSide: BorderSide(color: scheme.outline)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AzShape.control), borderSide: BorderSide(color: scheme.primary, width: 2)),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AzShape.surface))),
    ),
    dialogTheme: DialogThemeData(backgroundColor: scheme.surface, shape: box(AzShape.surface)),
    popupMenuTheme: PopupMenuThemeData(shape: box(AzShape.surface), color: scheme.surface),
    // Every snackbar gets a close cross: "saved" messages must not sit on the table.
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, showCloseIcon: true, shape: box(AzShape.surface)),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
    textTheme: _tabular(base.textTheme.apply(fontFamily: azFont, bodyColor: scheme.onSurface, displayColor: scheme.onSurface)),
  );
}
