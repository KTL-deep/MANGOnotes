import 'dart:io';
import 'package:flutter/material.dart';
import '../data/accent_color.dart';

/// Unified corner radius scale following `.agents/skills/mango-rounded-ui/SKILL.md`.
/// Shared vertical rhythm for settings, option sheets and inspectors.
abstract final class PanelSpacing {
  static const double tight = 4;
  static const double item = 6;
  static const double field = 8;
  static const double section = 12;
  static const double bottom = 16;

  static bool touch(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      };

  static double target(BuildContext context) => touch(context) ? 48 : 36;
  static double floatingFieldGap(BuildContext context) =>
      4 + MediaQuery.textScalerOf(context).scale(8);
}

class AppRadii {
  static const double xs = 10.0;
  static const double sm = 12.0;
  static const double md = 14.0;
  static const double lg = 18.0;
  static const double xl = 24.0;
  static const double pill = 999.0;

  static final BorderRadius brXs = BorderRadius.circular(xs);
  static final BorderRadius brSm = BorderRadius.circular(sm);
  static final BorderRadius brMd = BorderRadius.circular(md);
  static final BorderRadius brLg = BorderRadius.circular(lg);
  static final BorderRadius brXl = BorderRadius.circular(xl);
  static final BorderRadius brPill = BorderRadius.circular(pill);
}

class AccentOption {
  final String id;
  final String en;
  final String ru;
  final Color seed;
  final Color lightPrimary;
  final Color darkPrimary;
  final Color darkOnPrimary;

  const AccentOption({
    required this.id,
    required this.en,
    required this.ru,
    required this.seed,
    required this.lightPrimary,
    required this.darkPrimary,
    required this.darkOnPrimary,
  });
}

class FolioTheme {
  // The six stable IDs are persisted in existing libraries. Only their
  // visual definitions change: approved Natural Tones palette, with exact
  // swatches and adapted 4.65:1+ light/dark tokens.
  static const List<AccentOption> accents = [
    AccentOption(
      id: 'amber',
      en: 'Mango',
      ru: 'Манго',
      seed: Color(0xffd0a05a),
      lightPrimary: Color(0xff7d6036),
      darkPrimary: Color(0xffd0a05a),
      darkOnPrimary: Colors.black,
    ),
    AccentOption(
      id: 'sage',
      en: 'Sage',
      ru: 'Шалфей',
      seed: Color(0xff91ad83),
      lightPrimary: Color(0xff5a6b51),
      darkPrimary: Color(0xff92ae84),
      darkOnPrimary: Colors.black,
    ),
    AccentOption(
      id: 'blue',
      en: 'Blue',
      ru: 'Синий',
      seed: Color(0xff709caa),
      lightPrimary: Color(0xff4c6a74),
      darkPrimary: Color(0xff87acb8),
      darkOnPrimary: Colors.black,
    ),
    AccentOption(
      id: 'plum',
      en: 'Lavender',
      ru: 'Лаванда',
      seed: Color(0xffa08da9),
      lightPrimary: Color(0xff6e6175),
      darkPrimary: Color(0xffb0a0b8),
      darkOnPrimary: Colors.black,
    ),
    AccentOption(
      id: 'coral',
      en: 'Coral',
      ru: 'Коралл',
      seed: Color(0xffc58f73),
      lightPrimary: Color(0xff825e4c),
      darkPrimary: Color(0xffcb9b82),
      darkOnPrimary: Colors.black,
    ),
    AccentOption(
      id: 'slate',
      en: 'Graphite',
      ru: 'Графит',
      seed: Color(0xff94988d),
      lightPrimary: Color(0xff656760),
      darkPrimary: Color(0xffa4a79e),
      darkOnPrimary: Colors.black,
    ),
  ];

  /// Contrast ratio for opaque foreground/background colors (WCAG).
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    return la > lb ? (la + .05) / (lb + .05) : (lb + .05) / (la + .05);
  }

  /// Accent stroke for small graphical marks on an actual surface. All
  /// standard and custom accents use a contrast-safe primary/action token.
  static Color accentStrokeColor(ThemeData theme, Color background) {
    final scheme = theme.colorScheme;
    if (contrastRatio(scheme.primary, background) >= 3) {
      return scheme.primary;
    }
    final action = theme.textButtonTheme.style?.foregroundColor
        ?.resolve(const <WidgetState>{});
    if (action != null && contrastRatio(action, background) >= 3) {
      return action;
    }
    return contrastRatio(scheme.onSurface, background) >= 3
        ? scheme.onSurface : contrastingOnColor(background);
  }

  /// Keep dense note previews quiet without lowering normal-text contrast
  /// below WCAG. Resolve against the actual row, including custom accent tint.
  static Color notePreviewColor(Color foreground, Color background) {
    final neutral = contrastRatio(foreground, background) >= 4.5
        ? foreground : contrastingOnColor(background);
    var lo=0.0, hi=1.0;
    for(var step=0;step<8;step++) {
      final mid=(lo+hi)/2;
      if(contrastRatio(Color.lerp(neutral,background,mid)!,background)>=4.65) {
        lo=mid;
      } else {
        hi=mid;
      }
    }
    return Color.lerp(neutral,background,lo)!;
  }

  static Color contrastingOnColor(Color color) =>
      contrastRatio(color, Colors.black) >= contrastRatio(color, Colors.white)
      ? Colors.black
      : Colors.white;

  // Keep the chosen hue whenever possible; adapt a raw swatch only as much
  // as necessary for readable text, links and controls on all neutral surfaces.
  static Color _customPrimary(Color seed, {required bool dark}) {
    final surface = dark ? const Color(0xff393a35) : const Color(0xffe7e9e1);
    final end = dark ? Colors.white : Colors.black;
    for (var step = 0; step <= 100; step++) {
      final candidate = Color.lerp(seed, end, step / 100)!;
      if (contrastRatio(candidate, surface) >= 4.5) return candidate;
    }
    return end;
  }

  static AccentOption resolveAccent(String id) {
    final hex = AccentHex.normalize(id);
    if (hex != null) {
      final seed = Color(AccentHex.argb(hex)!);
      final darkPrimary = _customPrimary(seed, dark: true);
      return AccentOption(
        id: hex,
        en: 'Custom color',
        ru: 'Свой цвет',
        seed: seed,
        lightPrimary: _customPrimary(seed, dark: false),
        darkPrimary: darkPrimary,
        darkOnPrimary: contrastingOnColor(darkPrimary),
      );
    }
    return accents.where((a) => a.id == id).firstOrNull ?? accents.first;
  }

  static ThemeData build({required bool dark, required String accentId}) {
    final accent = resolveAccent(accentId);
    final surface = dark ? const Color(0xff1f2022) : const Color(0xffffffff);
    final surfaceLowest = dark
        ? const Color(0xff17181a)
        : const Color(0xffffffff);
    final surfaceLow = dark ? const Color(0xff191a1c) : const Color(0xfffbfaf8);
    final surfaceMid = dark ? const Color(0xff2c2d30) : const Color(0xfff2f1ef);
    final surfaceHigh = dark
        ? const Color(0xff27282b)
        : const Color(0xffffffff);
    final surfaceHighest = dark
        ? const Color(0xff393a35)
        : const Color(0xffe7e9e1);

    // Override ALL surfaceContainer tiers and disable surfaceTint so accent
    // seeds (like Amber) never tint dialogs, settings panels, or menus yellow.
    final cs =
        ColorScheme.fromSeed(
          seedColor: accent.seed,
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: dark ? accent.darkPrimary : accent.lightPrimary,
          onPrimary: dark ? accent.darkOnPrimary : Colors.white,
          surface: surface,
          surfaceContainerLowest: surfaceLowest,
          surfaceContainerLow: surfaceLow,
          surfaceContainer: surfaceMid,
          surfaceContainerHigh: surfaceHigh,
          surfaceContainerHighest: surfaceHighest,
          surfaceTint: Colors.transparent,
          outlineVariant: dark
              ? const Color(0xff414245)
              : const Color(0xffdededb),
          onSurface: dark ? const Color(0xfff6f3eb) : const Color(0xff1b1f1b),
          onSurfaceVariant: dark
              ? const Color(0xffb7b7b4)
              : const Color(0xff646660),
        );

    // Each preset has an adapted light and dark primary. Keep action text,
    // quotes, the logo and controls on the same accessible hue.
    final actionText = cs.primary;
    return ThemeData(
      useMaterial3: true,
      splashFactory: NoSplash.splashFactory,
      colorScheme: cs,
      fontFamily: Platform.isWindows ? 'Segoe UI' : null,
      scaffoldBackgroundColor: cs.surface,
      dividerColor: cs.outlineVariant,
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 420),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        textStyle: TextStyle(fontSize: 12, color: cs.onInverseSurface),
        decoration: BoxDecoration(
          color: cs.inverseSurface,
          borderRadius: AppRadii.brXs,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: actionText,
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: .8)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: actionText,
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brSm),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.brMd),
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: cs.outlineVariant.withValues(alpha: .7)),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        elevation: dark ? 10 : 8,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.brXl,
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: dark ? .5 : .45),
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadii.xl),
          ),
        ),
      ),
      cardTheme: CardThemeData(
        color: cs.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.brLg,
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: .45)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: false,
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: cs.primary, width: 1.5),
          borderRadius: AppRadii.brMd,
        ),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(
            color: cs.outlineVariant.withValues(alpha: .8),
          ),
          borderRadius: AppRadii.brMd,
        ),
        border: OutlineInputBorder(borderRadius: AppRadii.brMd),
      ),
      popupMenuTheme: PopupMenuThemeData(
        menuPadding: const EdgeInsets.symmetric(vertical: PanelSpacing.tight),
        color: cs.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.brLg,
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: dark ? .55 : .45),
          ),
        ),
        elevation: 8,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brPill),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: .6)),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: cs.onSurfaceVariant,
          minimumSize: const Size(34, 34),
          padding: const EdgeInsets.all(7),
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brXs),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }
}
