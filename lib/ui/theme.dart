import 'dart:io';
import 'package:flutter/material.dart';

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
    final cs = ColorScheme.fromSeed(
      seedColor: accent.seed,
      brightness: dark ? Brightness.dark : Brightness.light,
    ).copyWith(
      primary: dark ? accent.darkPrimary : accent.lightPrimary,
      onPrimary: dark ? accent.darkOnPrimary : Colors.white,
      surface: dark ? const Color(0xff1c1c1e) : Colors.white,
      surfaceContainerLowest: dark ? const Color(0xff121214) : Colors.white,
      surfaceContainerLow:
          dark ? const Color(0xff141416) : const Color(0xfff4f4f6),
      surfaceContainer:
          dark ? const Color(0xff2a2a2d) : const Color(0xffe8e8ed),
      outlineVariant:
          dark ? const Color(0xff38383c) : const Color(0xffd6d6dc),
      onSurface: dark ? const Color(0xfff5f5f7) : const Color(0xff1c1c1e),
      onSurfaceVariant:
          dark ? const Color(0xff9a9aa0) : const Color(0xff6e6e73),
    );

    return ThemeData(
      useMaterial3: true,
      splashFactory: NoSplash.splashFactory,
      colorScheme: cs,
      fontFamily: Platform.isWindows ? 'Segoe UI' : null,
      scaffoldBackgroundColor: cs.surface,
      dividerColor: cs.outlineVariant,
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        textStyle: TextStyle(fontSize: 12, color: cs.onInverseSurface),
        decoration: BoxDecoration(
          color: cs.inverseSurface,
          borderRadius: BorderRadius.circular(7),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        ),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: cs.primary, width: 1.4),
          borderRadius: BorderRadius.circular(8),
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        elevation: 6,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: cs.onSurfaceVariant,
          minimumSize: const Size(32, 32),
          padding: const EdgeInsets.all(7),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }
}
