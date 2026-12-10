import 'dart:io';
import 'package:flutter/material.dart';

/// Unified corner radius scale following `.agents/skills/mango-rounded-ui/SKILL.md`.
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
  static const List<AccentOption> accents = [
    AccentOption(
      id: 'amber',
      en: 'Amber',
      ru: 'Янтарь',
      seed: Color(0xffe6ac00),
      lightPrimary: Color(0xffc79600),
      darkPrimary: Color(0xffffd60a),
      darkOnPrimary: Color(0xff30240c),
    ),
    AccentOption(
      id: 'blue',
      en: 'Cobalt',
      ru: 'Кобальт',
      seed: Color(0xff2563eb),
      lightPrimary: Color(0xff1d5fd6),
      darkPrimary: Color(0xff60a5fa),
      darkOnPrimary: Color(0xff0b1e3d),
    ),
    AccentOption(
      id: 'sage',
      en: 'Sage',
      ru: 'Шалфей',
      seed: Color(0xff2e8b57),
      lightPrimary: Color(0xff2a7b50),
      darkPrimary: Color(0xff52c487),
      darkOnPrimary: Color(0xff0b2919),
    ),
    AccentOption(
      id: 'plum',
      en: 'Plum',
      ru: 'Слива',
      seed: Color(0xff8b5cf6),
      lightPrimary: Color(0xff7647d8),
      darkPrimary: Color(0xffb794f4),
      darkOnPrimary: Color(0xff22123d),
    ),
    AccentOption(
      id: 'coral',
      en: 'Coral',
      ru: 'Коралл',
      seed: Color(0xffe05d44),
      lightPrimary: Color(0xffc94c35),
      darkPrimary: Color(0xfff4846c),
      darkOnPrimary: Color(0xff38120a),
    ),
    AccentOption(
      id: 'slate',
      en: 'Graphite',
      ru: 'Графит',
      seed: Color(0xff5b6778),
      lightPrimary: Color(0xff475569),
      darkPrimary: Color(0xff94a3b8),
      darkOnPrimary: Color(0xff131a24),
    ),
  ];

  static AccentOption resolveAccent(String id) =>
      accents.where((a) => a.id == id).firstOrNull ?? accents.first;

  static ThemeData build({required bool dark, required String accentId}) {
    final accent = resolveAccent(accentId);
    final surface = dark ? const Color(0xff18181b) : const Color(0xffffffff);
    final surfaceLowest = dark
        ? const Color(0xff111113)
        : const Color(0xffffffff);
    final surfaceLow = dark
        ? const Color(0xff141417)
        : const Color(0xfff5f5f7);
    final surfaceMid = dark
        ? const Color(0xff242428)
        : const Color(0xffececf0);
    final surfaceHigh = dark
        ? const Color(0xff1e1e22)
        : const Color(0xffffffff);
    final surfaceHighest = dark
        ? const Color(0xff2c2c32)
        : const Color(0xffe4e4ea);

    // Override ALL surfaceContainer tiers and disable surfaceTint so accent
    // seeds (like Amber) never tint dialogs, settings panels, or menus yellow.
    final cs = ColorScheme.fromSeed(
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
          ? const Color(0xff34343a)
          : const Color(0xffdcdce2),
      onSurface: dark ? const Color(0xfff5f5f7) : const Color(0xff18181b),
      onSurfaceVariant: dark
          ? const Color(0xff9a9aa2)
          : const Color(0xff6b6b72),
    );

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
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: .8)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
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
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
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
          borderSide: BorderSide(color: cs.outlineVariant.withValues(alpha: .8)),
          borderRadius: AppRadii.brMd,
        ),
        border: OutlineInputBorder(borderRadius: AppRadii.brMd),
      ),
      popupMenuTheme: PopupMenuThemeData(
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
