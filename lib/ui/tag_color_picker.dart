import 'package:flutter/material.dart';

import '../data/tag_tone.dart';
import '../library.dart';
import 'tag_pill.dart';

String tagColorAction(Library lib) => lib.t('Tag color…', 'Цвет тега…');

Future<void> showTagColorPicker(
  BuildContext context,
  Library lib,
  String tag,
) async {
  final current = lib.tagColorFor(tag);
  final selection = await showDialog<({TagTone? tone})>(
    context: context,
    builder: (ctx) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      return SimpleDialog(
        title: Text(lib.t('Color for $tag', 'Цвет тега $tag')),
        children: [
          for (final tone in <TagTone?>[null, ...TagTone.values])
            _ToneOption(
              key: ValueKey('tag-color-${tone?.name ?? 'auto'}'),
              label: _toneLabel(lib, tone),
              colors: TagColors.forTag(tag, dark: dark, tone: tone),
              selected: current == tone,
              onPressed: () => Navigator.pop(ctx, (tone: tone)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 6),
            child: Text(
              lib.t(
                'Colors are saved on this device.',
                'Цвета сохраняются на этом устройстве.',
              ),
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ),
        ],
      );
    },
  );
  if (selection == null || selection.tone == current) return;
  try {
    await lib.setTagColor(tag, selection.tone);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            lib.t(
              'Could not save tag color.',
              'Не удалось сохранить цвет тега.',
            ),
          ),
        ),
      );
    }
    debugPrint('Could not save tag color: $error');
  }
}

String _toneLabel(Library lib, TagTone? tone) => switch (tone) {
  null => lib.t('Auto', 'Авто'),
  TagTone.amber => lib.t('Amber', 'Янтарь'),
  TagTone.coral => lib.t('Coral', 'Коралл'),
  TagTone.sage => lib.t('Sage', 'Шалфей'),
  TagTone.teal => lib.t('Teal', 'Бирюза'),
  TagTone.denim => lib.t('Denim', 'Деним'),
  TagTone.lavender => lib.t('Lavender', 'Лаванда'),
  TagTone.rose => lib.t('Rose', 'Роза'),
  TagTone.slate => lib.t('Slate', 'Сланец'),
};

class _ToneOption extends StatelessWidget {
  final String label;
  final ({Color dot, Color background, Color label}) colors;
  final bool selected;
  final VoidCallback onPressed;

  const _ToneOption({
    super.key,
    required this.label,
    required this.colors,
    required this.selected,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: SimpleDialogOption(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      onPressed: onPressed,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Row(
          children: [
            Flexible(
              fit: FlexFit.tight,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: colors.background,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.dot,
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: 8),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            label,
                            style: TextStyle(color: colors.label),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (selected) const Icon(Icons.check_rounded, size: 20),
          ],
        ),
      ),
    ),
  );
}
