import 'package:flutter/material.dart';

import '../data/accent_color.dart';
import 'theme.dart';

/// The color stays a local draft until confirmation. No settings are written
/// by the dialog itself, so dismissing it is a true cancel.
class CustomAccentDialog extends StatefulWidget {
  final String initialHex;
  final bool russian;
  const CustomAccentDialog({
    super.key,
    required this.initialHex,
    required this.russian,
  });

  @override
  State<CustomAccentDialog> createState() => _CustomAccentDialogState();
}

class _CustomAccentDialogState extends State<CustomAccentDialog> {
  late final _controller = TextEditingController(text: widget.initialHex);
  String t(String en, String ru) => widget.russian ? ru : en;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _apply() {
    final current = AccentHex.normalize(_controller.text);
    if (current != null) Navigator.pop(context, current);
  }

  @override
  Widget build(BuildContext context) {
    final hex = AccentHex.normalize(_controller.text);
    final accent = hex == null ? null : FolioTheme.resolveAccent(hex);
    final cs = Theme.of(context).colorScheme;
    Widget sample(String label, Color bg, Color primary) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: cs.outlineVariant),
        borderRadius: AppRadii.brXs,
      ),
      child: Text(
        label,
        style: TextStyle(color: primary, fontWeight: FontWeight.w600),
      ),
    );
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      key: const ValueKey('custom-accent-dialog'),
      title: Text(t('Custom color', 'Свой цвет')),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                key: const ValueKey('custom-accent-preview'),
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent?.seed ?? cs.surfaceContainerHighest,
                  border: Border.all(color: cs.outline),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(hex ?? t('Invalid HEX', 'Неверный HEX'))),
            ],
          ),
          const SizedBox(height: PanelSpacing.section),
          TextField(
            key: const ValueKey('custom-accent-input'),
            controller: _controller,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'HEX',
              hintText: '#A1B2C3',
              errorText: hex == null
                  ? t(
                      'Enter 6 HEX digits (0–9, A–F).',
                      'Введите 6 HEX-символов (0–9, A–F).',
                    )
                  : null,
              errorMaxLines: 3,
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _apply(),
          ),
          if (accent != null) ...[
            const SizedBox(height: PanelSpacing.field),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                sample(
                  t('Light', 'Светлая'),
                  Colors.white,
                  accent.lightPrimary,
                ),
                sample(
                  t('Dark', 'Тёмная'),
                  const Color(0xff1f2022),
                  accent.darkPrimary,
                ),
              ],
            ),
            const SizedBox(height: PanelSpacing.item),
            Text(
              t(
                'The shade adapts for readability in each theme.',
                'Оттенок адаптируется для читаемости в каждой теме.',
              ),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('custom-accent-cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(t('Cancel', 'Отмена')),
        ),
        FilledButton(
          key: const ValueKey('custom-accent-confirm'),
          onPressed: hex == null ? null : _apply,
          child: Text(t('Apply', 'Применить')),
        ),
      ],
    );
  }
}
