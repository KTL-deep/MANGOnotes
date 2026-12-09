import 'package:flutter/material.dart';
import '../library.dart';
import '../platform.dart';

/// Displays spelling issues found by Windows Spell Checking API with
/// one-click replacement and custom dictionary management.
Future<void> showSpellcheckDialog({
  required BuildContext context,
  required Library lib,
  required String text,
  required List<Map<String, dynamic>> issues,
  required void Function(int start, int length, String replacement) onReplace,
  required Future<void> Function(String word) onAddToDictionary,
}) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.spellcheck, size: 20),
          const SizedBox(width: 10),
          Text(lib.t('Spelling & Dictionary', 'Орфография и словарь')),
        ],
      ),
      content: SizedBox(
        width: 440,
        height: 340,
        child: issues.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      size: 36,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      lib.t(
                        'No spelling issues found.',
                        'Ошибок орфографии не найдено.',
                      ),
                    ),
                  ],
                ),
              )
            : ListView.separated(
                itemCount: issues.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final issue = issues[index];
                  final word = issue['word'] as String;
                  final start = (issue['start'] as num).toInt();
                  final len = (issue['length'] as num).toInt();
                  final suggestions = (issue['suggestions'] as List? ?? const [])
                      .cast<String>();
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                word,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  decoration: TextDecoration.underline,
                                  decorationColor: Colors.red,
                                  decorationStyle: TextDecorationStyle.wavy,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () async {
                                await onAddToDictionary(word);
                                if (context.mounted) Navigator.pop(context);
                              },
                              child: Text(
                                lib.t('Add to dictionary', 'В словарь'),
                              ),
                            ),
                          ],
                        ),
                        if (suggestions.isNotEmpty)
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final s in suggestions)
                                ActionChip(
                                  label: Text(s),
                                  onPressed: () {
                                    onReplace(start, len, s);
                                    Navigator.pop(context);
                                  },
                                ),
                            ],
                          ),
                      ],
                    ),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            showCustomDictionaryDialog(context, lib);
          },
          child: Text(
            lib.t(
              'Manage dictionary (${lib.customDictionary.length})',
              'Словарь (${lib.customDictionary.length})',
            ),
          ),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(lib.t('Done', 'Готово')),
        ),
      ],
    ),
  );
}

Future<void> showCustomDictionaryDialog(BuildContext context, Library lib) async {
  final addCtrl = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(lib.t('Custom Dictionary', 'Пользовательский словарь')),
        content: SizedBox(
          width: 400,
          height: 320,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: addCtrl,
                      decoration: InputDecoration(
                        hintText: lib.t('Add word…', 'Добавить слово…'),
                      ),
                      onSubmitted: (v) async {
                        if (v.trim().isNotEmpty) {
                          await lib.addDictionaryWord(v.trim());
                          await Native.addDictionaryWord(
                            v.trim(),
                            lang: lib.ru ? 'ru-RU' : 'en-US',
                          );
                          addCtrl.clear();
                          setState(() {});
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () async {
                      final w = addCtrl.text.trim();
                      if (w.isEmpty) return;
                      await lib.addDictionaryWord(w);
                      await Native.addDictionaryWord(
                        w,
                        lang: lib.ru ? 'ru-RU' : 'en-US',
                      );
                      addCtrl.clear();
                      setState(() {});
                    },
                    child: Text(lib.t('Add', 'Добавить')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: lib.customDictionary.isEmpty
                    ? Center(
                        child: Text(
                          lib.t('No custom words yet.', 'Словарь пуст.'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: lib.customDictionary.length,
                        itemBuilder: (context, i) {
                          final w = lib.customDictionary[i];
                          return ListTile(
                            dense: true,
                            title: Text(w),
                            trailing: IconButton(
                              tooltip: lib.t('Remove', 'Удалить'),
                              onPressed: () async {
                                await lib.removeDictionaryWord(w);
                                setState(() {});
                              },
                              icon: const Icon(Icons.delete_outline, size: 18),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(lib.t('Done', 'Готово')),
          ),
        ],
      ),
    ),
  );
  addCtrl.dispose();
}

/// Offline-first translation helper for selected text (respecting privacy:
/// never sends note content to external servers without user configuration).
Future<String?> showTranslateSelectionDialog({
  required BuildContext context,
  required Library lib,
  required String selectedText,
}) async {
  const dictEnToRu = <String, String>{
    'hello': 'привет',
    'world': 'мир',
    'note': 'заметка',
    'notes': 'заметки',
    'folder': 'папка',
    'task': 'задача',
    'meeting': 'встреча',
    'project': 'проект',
    'idea': 'идея',
    'important': 'важно',
    'today': 'сегодня',
    'tomorrow': 'завтра',
    'yesterday': 'вчера',
    'summary': 'резюме',
    'plan': 'план',
    'draft': 'черновик',
    'done': 'готово',
    'yes': 'да',
    'no': 'нет',
    'thanks': 'спасибо',
    'thank you': 'спасибо',
    'good morning': 'доброе утро',
  };
  final dictRuToEn = <String, String>{
    for (final e in dictEnToRu.entries) e.value: e.key,
  };

  bool toRussian = !RegExp(r'[\u0400-\u04FF]').hasMatch(selectedText);
  String translateOffline(String src, bool intoRu) {
    final trimmed = src.trim();
    final map = intoRu ? dictEnToRu : dictRuToEn;
    final exact = map[trimmed.toLowerCase()];
    if (exact != null) return exact;
    final words = trimmed.split(RegExp(r'\s+'));
    int hits = 0;
    final out = words.map((w) {
      final clean = w.toLowerCase().replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
      final rep = map[clean];
      if (rep != null) {
        hits++;
        return rep;
      }
      return w;
    }).join(' ');
    if (hits > 0) return out;
    return '';
  }

  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final preview = translateOffline(selectedText, toRussian);
        final cs = Theme.of(context).colorScheme;
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.translate, size: 20),
              const SizedBox(width: 10),
              Text(lib.t('Translate Selection', 'Перевод выделенного текста')),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text(lib.t('English → Russian', 'Английский → Русский')),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text(lib.t('Russian → English', 'Русский → Английский')),
                    ),
                  ],
                  selected: {toRussian},
                  onSelectionChanged: (v) => setState(() => toRussian = v.first),
                ),
                const SizedBox(height: 14),
                Text(
                  lib.t('Source', 'Исходный текст'),
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SelectableText(selectedText),
                ),
                const SizedBox(height: 12),
                Text(
                  lib.t('Offline translation', 'Локальный перевод'),
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    preview.isNotEmpty
                        ? preview
                        : lib.t(
                            'Offline glossary has no match for this phrase. Full neural translation will be available after configuring a local Ollama model or translation provider in Stage 13 (no data is sent externally).',
                            'Встроенный офлайн-словарь не содержит точного перевода этой фразы. Полный перевод станет доступен после подключения локальной модели Ollama или провайдера на Этапе 13 (данные не отправляются наружу).',
                          ),
                    style: TextStyle(
                      color: preview.isNotEmpty ? cs.onSurface : cs.onSurfaceVariant,
                    ),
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
            if (preview.isNotEmpty)
              FilledButton(
                onPressed: () => Navigator.pop(context, preview),
                child: Text(lib.t('Replace selection', 'Заменить выделение')),
              ),
          ],
        );
      },
    ),
  );
}
