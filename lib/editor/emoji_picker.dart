import 'package:flutter/material.dart';
import '../library.dart';

class _SymbolCategory {
  final String en;
  final String ru;
  final List<String> items;
  const _SymbolCategory(this.en, this.ru, this.items);
}

const List<_SymbolCategory> _categories = [
  _SymbolCategory('Common', 'Частые', [
    '😀', '😊', '🙂', '😉', '😎', '🤔', '👍', '👏', '🙏', '🔥', '✨', '⭐',
    '💡', '📌', '📝', '✅', '❌', '⚠️', '❤️', '🎯', '🚀', '📅', '⏰', '🔔',
  ]),
  _SymbolCategory('Typography & Punctuation', 'Типографика', [
    '—', '–', '…', '«', '»', '“', '”', '„', '№', '§', '¶', '•',
    '◦', '▪', '©', '®', '™', '°', '′', '″', '†', '‡', '‰', '·',
  ]),
  _SymbolCategory('Arrows & Math', 'Стрелки и математика', [
    '→', '←', '↑', '↓', '↔', '⇒', '⇐', '⇔', '±', '×', '÷', '≈',
    '≠', '≤', '≥', '∞', '√', '∑', '∏', 'π', 'Δ', 'Ω', 'µ', '∈',
  ]),
  _SymbolCategory('Currency & Marks', 'Валюты и символы', [
    '₽', '€', '\$', '£', '¥', '₿', '¢', '✓', '✔', '✗', '✘', '☐',
    '☑', '☒', '★', '☆', '♠', '♣', '♥', '♦', '♪', '♫', '⌘', '⌥',
  ]),
];

Future<String?> showEmojiAndSymbolPicker(BuildContext context, Library lib) async {
  String filter = '';
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final cs = Theme.of(context).colorScheme;
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.emoji_emotions_outlined, size: 20),
              const SizedBox(width: 10),
              Text(lib.t('Emoji & Symbols', 'Эмодзи и спецсимволы')),
            ],
          ),
          content: SizedBox(
            width: 420,
            height: 380,
            child: Column(
              children: [
                TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: lib.t('Filter category…', 'Фильтр категории…'),
                    prefixIcon: const Icon(Icons.search, size: 18),
                  ),
                  onChanged: (v) => setState(() => filter = v.trim().toLowerCase()),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ListView(
                    children: [
                      for (final cat in _categories)
                        if (filter.isEmpty ||
                            cat.en.toLowerCase().contains(filter) ||
                            cat.ru.toLowerCase().contains(filter)) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
                            child: Text(
                              lib.t(cat.en, cat.ru),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (final sym in cat.items)
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () => Navigator.pop(context, sym),
                                  child: Container(
                                    width: 38,
                                    height: 38,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: cs.surfaceContainerLow,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      sym,
                                      style: const TextStyle(fontSize: 18),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(lib.t('Close', 'Закрыть')),
            ),
          ],
        );
      },
    ),
  );
}
