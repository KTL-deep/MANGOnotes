import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum ShortcutCategory { workspace, formatting }

/// Descriptor for a user-configurable keyboard shortcut.
class ShortcutSpec {
  final String id;
  final String en;
  final String ru;
  final String defaultCombo;
  final bool isGlobal;
  final ShortcutCategory category;

  const ShortcutSpec({
    required this.id,
    required this.en,
    required this.ru,
    required this.defaultCombo,
    this.isGlobal = false,
    this.category = ShortcutCategory.workspace,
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
  // Formatting shortcuts
  ShortcutSpec(
    id: 'fmtBold',
    en: 'Bold',
    ru: 'Жирный',
    defaultCombo: 'Ctrl+B',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtItalic',
    en: 'Italic',
    ru: 'Курсив',
    defaultCombo: 'Ctrl+I',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtUnderline',
    en: 'Underline',
    ru: 'Подчёркнутый',
    defaultCombo: 'Ctrl+U',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtStrike',
    en: 'Strikethrough',
    ru: 'Зачёркнутый',
    defaultCombo: 'Ctrl+Shift+X',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtHighlight',
    en: 'Highlight',
    ru: 'Выделение цветом',
    defaultCombo: 'Ctrl+Shift+E',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtHeading',
    en: 'Heading',
    ru: 'Заголовок',
    defaultCombo: 'Ctrl+Shift+H',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtSubheading',
    en: 'Subheading',
    ru: 'Подзаголовок',
    defaultCombo: 'Ctrl+Shift+J',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtBody',
    en: 'Body text',
    ru: 'Основной текст',
    defaultCombo: 'Ctrl+Shift+B',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtMono',
    en: 'Monospaced',
    ru: 'Моноширинный',
    defaultCombo: 'Ctrl+Shift+M',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtQuote',
    en: 'Block quote',
    ru: 'Цитата',
    defaultCombo: "Ctrl+'",
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtBulletList',
    en: 'Bullet list',
    ru: 'Маркированный список',
    defaultCombo: 'Ctrl+Shift+7',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtDashList',
    en: 'Dash list',
    ru: 'Список с тире',
    defaultCombo: 'Ctrl+Shift+8',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtNumberList',
    en: 'Numbered list',
    ru: 'Нумерованный список',
    defaultCombo: 'Ctrl+Shift+9',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtChecklist',
    en: 'Checklist',
    ru: 'Чек-лист',
    defaultCombo: 'Ctrl+Shift+L',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtToggleCheck',
    en: 'Toggle task done',
    ru: 'Отметить задачу',
    defaultCombo: 'Ctrl+Shift+U',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtDivider',
    en: 'Divider line',
    ru: 'Разделительная линия',
    defaultCombo: 'Ctrl+L',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtLink',
    en: 'Insert / edit link',
    ru: 'Вставить / изменить ссылку',
    defaultCombo: 'Ctrl+K',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtTable',
    en: 'Insert table',
    ru: 'Вставить таблицу',
    defaultCombo: 'Ctrl+Alt+T',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtClear',
    en: 'Clear formatting',
    ru: 'Сбросить форматирование',
    defaultCombo: 'Ctrl+Shift+Space',
    category: ShortcutCategory.formatting,
  ),
  ShortcutSpec(
    id: 'fmtPanel',
    en: 'Formatting panel (Aa)',
    ru: 'Панель форматирования (Aa)',
    defaultCombo: 'Ctrl+Shift+P',
    category: ShortcutCategory.formatting,
  ),
];

/// Layout-independent [ShortcutActivator] that matches a shortcut by its
/// physical key (e.g. `KeyB` works for both English `Ctrl+B` and Russian
/// `Ctrl+И`), using [logicalKey] for keys without a physical mapping and
/// keeping English display labels in Settings.
class PhysicalShortcutActivator extends ShortcutActivator {
  final LogicalKeyboardKey logicalKey;
  final PhysicalKeyboardKey? physicalKey;
  final bool control;
  final bool shift;
  final bool alt;
  final bool meta;
  final bool includeRepeats;

  const PhysicalShortcutActivator(
    this.logicalKey, {
    this.physicalKey,
    this.control = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
    this.includeRepeats = false,
  });

  // Returning null ensures Flutter's ShortcutManager tests [accepts] on every
  // key event regardless of OS keyboard layout (e.g. Russian Cyrillic logical
  // keys matching physical KeyB/KeyN/KeyZ).
  @override
  Iterable<LogicalKeyboardKey>? get triggers => null;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    if (event is! KeyDownEvent && (!includeRepeats || event is! KeyRepeatEvent)) {
      return false;
    }
    if (state.isControlPressed != control ||
        state.isShiftPressed != shift ||
        state.isAltPressed != alt ||
        state.isMetaPressed != meta) {
      return false;
    }
    return physicalKey == null
        ? event.logicalKey == logicalKey
        : event.physicalKey == physicalKey;
  }

  @override
  String debugDescribeKeys() {
    final parts = <String>[
      if (control) 'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      if (meta) 'Meta',
      ShortcutCodec.nameForKey(logicalKey) ?? logicalKey.keyLabel,
    ];
    return parts.join('+');
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhysicalShortcutActivator &&
          other.logicalKey == logicalKey &&
          other.physicalKey == physicalKey &&
          other.control == control &&
          other.shift == shift &&
          other.alt == alt &&
          other.meta == meta &&
          other.includeRepeats == includeRepeats;

  @override
  int get hashCode => Object.hash(
    logicalKey,
    physicalKey,
    control,
    shift,
    alt,
    meta,
    includeRepeats,
  );
}

/// Layout-independent standard text editing shortcuts so Ctrl+C / Ctrl+X /
/// Ctrl+V / Ctrl+A / Ctrl+Z / Ctrl+Y work identically regardless of active OS
/// keyboard layout (e.g. Russian Cyrillic vs English) across every text input.
final Map<ShortcutActivator, Intent> kPhysicalTextEditingShortcuts =
    <ShortcutActivator, Intent>{
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyC,
        physicalKey: PhysicalKeyboardKey.keyC,
        control: true,
      ): CopySelectionTextIntent.copy,
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyX,
        physicalKey: PhysicalKeyboardKey.keyX,
        control: true,
      ): const CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyV,
        physicalKey: PhysicalKeyboardKey.keyV,
        control: true,
      ): const PasteTextIntent(SelectionChangedCause.keyboard),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
        control: true,
      ): const SelectAllTextIntent(SelectionChangedCause.keyboard),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyZ,
        physicalKey: PhysicalKeyboardKey.keyZ,
        control: true,
      ): const UndoTextIntent(SelectionChangedCause.keyboard),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyY,
        physicalKey: PhysicalKeyboardKey.keyY,
        control: true,
      ): const RedoTextIntent(SelectionChangedCause.keyboard),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyZ,
        physicalKey: PhysicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): const RedoTextIntent(SelectionChangedCause.keyboard),
    };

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

  /// Physical-key mapping so shortcuts fire and capture identically regardless
  /// of active OS keyboard layout (e.g. Russian/Cyrillic vs English/US).
  static final Map<PhysicalKeyboardKey, String> _physicalToName = {
    PhysicalKeyboardKey.keyA: 'A',
    PhysicalKeyboardKey.keyB: 'B',
    PhysicalKeyboardKey.keyC: 'C',
    PhysicalKeyboardKey.keyD: 'D',
    PhysicalKeyboardKey.keyE: 'E',
    PhysicalKeyboardKey.keyF: 'F',
    PhysicalKeyboardKey.keyG: 'G',
    PhysicalKeyboardKey.keyH: 'H',
    PhysicalKeyboardKey.keyI: 'I',
    PhysicalKeyboardKey.keyJ: 'J',
    PhysicalKeyboardKey.keyK: 'K',
    PhysicalKeyboardKey.keyL: 'L',
    PhysicalKeyboardKey.keyM: 'M',
    PhysicalKeyboardKey.keyN: 'N',
    PhysicalKeyboardKey.keyO: 'O',
    PhysicalKeyboardKey.keyP: 'P',
    PhysicalKeyboardKey.keyQ: 'Q',
    PhysicalKeyboardKey.keyR: 'R',
    PhysicalKeyboardKey.keyS: 'S',
    PhysicalKeyboardKey.keyT: 'T',
    PhysicalKeyboardKey.keyU: 'U',
    PhysicalKeyboardKey.keyV: 'V',
    PhysicalKeyboardKey.keyW: 'W',
    PhysicalKeyboardKey.keyX: 'X',
    PhysicalKeyboardKey.keyY: 'Y',
    PhysicalKeyboardKey.keyZ: 'Z',
    PhysicalKeyboardKey.digit0: '0',
    PhysicalKeyboardKey.digit1: '1',
    PhysicalKeyboardKey.digit2: '2',
    PhysicalKeyboardKey.digit3: '3',
    PhysicalKeyboardKey.digit4: '4',
    PhysicalKeyboardKey.digit5: '5',
    PhysicalKeyboardKey.digit6: '6',
    PhysicalKeyboardKey.digit7: '7',
    PhysicalKeyboardKey.digit8: '8',
    PhysicalKeyboardKey.digit9: '9',
    PhysicalKeyboardKey.f1: 'F1',
    PhysicalKeyboardKey.f2: 'F2',
    PhysicalKeyboardKey.f3: 'F3',
    PhysicalKeyboardKey.f4: 'F4',
    PhysicalKeyboardKey.f5: 'F5',
    PhysicalKeyboardKey.f6: 'F6',
    PhysicalKeyboardKey.f7: 'F7',
    PhysicalKeyboardKey.f8: 'F8',
    PhysicalKeyboardKey.f9: 'F9',
    PhysicalKeyboardKey.f10: 'F10',
    PhysicalKeyboardKey.f11: 'F11',
    PhysicalKeyboardKey.f12: 'F12',
    PhysicalKeyboardKey.backslash: '\\',
    PhysicalKeyboardKey.comma: ',',
    PhysicalKeyboardKey.period: '.',
    PhysicalKeyboardKey.slash: '/',
    PhysicalKeyboardKey.minus: '-',
    PhysicalKeyboardKey.equal: '=',
    PhysicalKeyboardKey.bracketLeft: '[',
    PhysicalKeyboardKey.bracketRight: ']',
    PhysicalKeyboardKey.semicolon: ';',
    PhysicalKeyboardKey.quote: "'",
    PhysicalKeyboardKey.backquote: '`',
    PhysicalKeyboardKey.space: 'Space',
    PhysicalKeyboardKey.arrowLeft: 'Left',
    PhysicalKeyboardKey.arrowRight: 'Right',
    PhysicalKeyboardKey.arrowUp: 'Up',
    PhysicalKeyboardKey.arrowDown: 'Down',
  };

  static final Map<String, PhysicalKeyboardKey> _nameToPhysical = {
    for (final e in _physicalToName.entries) e.value: e.key,
  };

  static String? nameForKey(LogicalKeyboardKey key) => _keyToName[key];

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
    // Prefer physical key name so Settings always displays canonical English
    // key labels even when captured on a Russian keyboard layout.
    final name = _physicalToName[event.physicalKey] ?? _keyToName[key];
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

  static PhysicalShortcutActivator? parse(String? combo) {
    if (combo == null) return null;
    final trimmed = combo.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'off') return null;
    bool ctrl = false;
    bool alt = false;
    bool shift = false;
    String? canonicalName;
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
        final matchKey = _nameToKey[p] ?? _nameToKey[p.toUpperCase()];
        if (matchKey != null) {
          key = matchKey;
          canonicalName = _keyToName[matchKey];
        }
      }
    }
    if (key == null) return null;
    final phys = canonicalName != null ? _nameToPhysical[canonicalName] : null;
    return PhysicalShortcutActivator(
      key,
      physicalKey: phys,
      control: ctrl,
      alt: alt,
      shift: shift,
    );
  }
}
