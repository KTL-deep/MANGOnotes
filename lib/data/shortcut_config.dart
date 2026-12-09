import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Descriptor for a user-configurable keyboard shortcut.
class ShortcutSpec {
  final String id;
  final String en;
  final String ru;
  final String defaultCombo;
  final bool isGlobal;

  const ShortcutSpec({
    required this.id,
    required this.en,
    required this.ru,
    required this.defaultCombo,
    this.isGlobal = false,
  });
}

const List<ShortcutSpec> kShortcutSpecs = [
  ShortcutSpec(
    id: 'quickNote',
    en: 'Quick Note (global)',
    ru: 'Быстрая заметка (глобально)',
    defaultCombo: 'Ctrl+Alt+Q',
    isGlobal: true,
  ),
  ShortcutSpec(
    id: 'newNote',
    en: 'New note',
    ru: 'Новая заметка',
    defaultCombo: 'Ctrl+N',
  ),
  ShortcutSpec(
    id: 'newFolder',
    en: 'New folder',
    ru: 'Новая папка',
    defaultCombo: 'Ctrl+Shift+N',
  ),
  ShortcutSpec(
    id: 'duplicateNote',
    en: 'Duplicate note',
    ru: 'Дублировать заметку',
    defaultCombo: 'Ctrl+D',
  ),
  ShortcutSpec(
    id: 'search',
    en: 'Search notes',
    ru: 'Поиск по заметкам',
    defaultCombo: 'Ctrl+F',
  ),
  ShortcutSpec(
    id: 'toggleSidebar',
    en: 'Toggle sidebar',
    ru: 'Скрыть/показать боковую панель',
    defaultCombo: 'Ctrl+\\',
  ),
  ShortcutSpec(
    id: 'listView',
    en: 'List view',
    ru: 'Вид списка',
    defaultCombo: 'Ctrl+1',
  ),
  ShortcutSpec(
    id: 'galleryView',
    en: 'Gallery view',
    ru: 'Вид галереи',
    defaultCombo: 'Ctrl+2',
  ),
  ShortcutSpec(
    id: 'toggleFullscreen',
    en: 'Fullscreen',
    ru: 'Полноэкранный режим',
    defaultCombo: 'F11',
  ),
  ShortcutSpec(
    id: 'settings',
    en: 'Settings',
    ru: 'Настройки',
    defaultCombo: 'Ctrl+,',
  ),
  ShortcutSpec(
    id: 'closeWindow',
    en: 'Close window',
    ru: 'Закрыть окно',
    defaultCombo: 'Ctrl+W',
  ),
];

class ShortcutCodec {
  static final Map<String, LogicalKeyboardKey> _nameToKey = {
    'A': LogicalKeyboardKey.keyA,
    'B': LogicalKeyboardKey.keyB,
    'C': LogicalKeyboardKey.keyC,
    'D': LogicalKeyboardKey.keyD,
    'E': LogicalKeyboardKey.keyE,
    'F': LogicalKeyboardKey.keyF,
    'G': LogicalKeyboardKey.keyG,
    'H': LogicalKeyboardKey.keyH,
    'I': LogicalKeyboardKey.keyI,
    'J': LogicalKeyboardKey.keyJ,
    'K': LogicalKeyboardKey.keyK,
    'L': LogicalKeyboardKey.keyL,
    'M': LogicalKeyboardKey.keyM,
    'N': LogicalKeyboardKey.keyN,
    'O': LogicalKeyboardKey.keyO,
    'P': LogicalKeyboardKey.keyP,
    'Q': LogicalKeyboardKey.keyQ,
    'R': LogicalKeyboardKey.keyR,
    'S': LogicalKeyboardKey.keyS,
    'T': LogicalKeyboardKey.keyT,
    'U': LogicalKeyboardKey.keyU,
    'V': LogicalKeyboardKey.keyV,
    'W': LogicalKeyboardKey.keyW,
    'X': LogicalKeyboardKey.keyX,
    'Y': LogicalKeyboardKey.keyY,
    'Z': LogicalKeyboardKey.keyZ,
    '0': LogicalKeyboardKey.digit0,
    '1': LogicalKeyboardKey.digit1,
    '2': LogicalKeyboardKey.digit2,
    '3': LogicalKeyboardKey.digit3,
    '4': LogicalKeyboardKey.digit4,
    '5': LogicalKeyboardKey.digit5,
    '6': LogicalKeyboardKey.digit6,
    '7': LogicalKeyboardKey.digit7,
    '8': LogicalKeyboardKey.digit8,
    '9': LogicalKeyboardKey.digit9,
    'F1': LogicalKeyboardKey.f1,
    'F2': LogicalKeyboardKey.f2,
    'F3': LogicalKeyboardKey.f3,
    'F4': LogicalKeyboardKey.f4,
    'F5': LogicalKeyboardKey.f5,
    'F6': LogicalKeyboardKey.f6,
    'F7': LogicalKeyboardKey.f7,
    'F8': LogicalKeyboardKey.f8,
    'F9': LogicalKeyboardKey.f9,
    'F10': LogicalKeyboardKey.f10,
    'F11': LogicalKeyboardKey.f11,
    'F12': LogicalKeyboardKey.f12,
    '\\': LogicalKeyboardKey.backslash,
    ',': LogicalKeyboardKey.comma,
    '.': LogicalKeyboardKey.period,
    '/': LogicalKeyboardKey.slash,
    '-': LogicalKeyboardKey.minus,
    '=': LogicalKeyboardKey.equal,
    '[': LogicalKeyboardKey.bracketLeft,
    ']': LogicalKeyboardKey.bracketRight,
    ';': LogicalKeyboardKey.semicolon,
    "'": LogicalKeyboardKey.quoteSingle,
    '`': LogicalKeyboardKey.backquote,
    'Space': LogicalKeyboardKey.space,
    'Left': LogicalKeyboardKey.arrowLeft,
    'Right': LogicalKeyboardKey.arrowRight,
    'Up': LogicalKeyboardKey.arrowUp,
    'Down': LogicalKeyboardKey.arrowDown,
  };

  static final Map<LogicalKeyboardKey, String> _keyToName = {
    for (final e in _nameToKey.entries) e.value: e.key,
  };

  static bool isModifierKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.control ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.alt ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.shift ||
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.meta ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight;

  static String? formatFromEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return null;
    final key = event.logicalKey;
    if (isModifierKey(key)) return null;
    final name = _keyToName[key];
    if (name == null) return null;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final isFunctionKey = name.startsWith('F') && name.length >= 2;
    if (!ctrl && !alt && !isFunctionKey) return null;
    final parts = <String>[
      if (ctrl) 'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      name,
    ];
    return parts.join('+');
  }

  static SingleActivator? parse(String? combo) {
    if (combo == null) return null;
    final trimmed = combo.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'off') return null;
    bool ctrl = false;
    bool alt = false;
    bool shift = false;
    LogicalKeyboardKey? key;
    for (final raw in trimmed.split('+')) {
      final p = raw.trim();
      if (p.isEmpty) continue;
      final lower = p.toLowerCase();
      if (lower == 'ctrl' || lower == 'control') {
        ctrl = true;
      } else if (lower == 'alt') {
        alt = true;
      } else if (lower == 'shift') {
        shift = true;
      } else {
        key = _nameToKey[p] ?? _nameToKey[p.toUpperCase()];
      }
    }
    if (key == null) return null;
    return SingleActivator(key, control: ctrl, alt: alt, shift: shift);
  }
}
