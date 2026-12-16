import 'package:flutter/material.dart';

class NoteFindBar extends StatefulWidget {
  final bool russian;
  final int count;
  final int index;
  final ValueChanged<String> onQuery;
  final ValueChanged<int> onStep;
  final void Function(String replacement, bool all) onReplace;
  final VoidCallback onClose;

  const NoteFindBar({
    super.key,
    required this.russian,
    required this.count,
    required this.index,
    required this.onQuery,
    required this.onStep,
    required this.onReplace,
    required this.onClose,
  });

  @override
  State<NoteFindBar> createState() => _NoteFindBarState();
}

class _NoteFindBarState extends State<NoteFindBar> {
  final replacement = TextEditingController();
  bool showReplace = false;

  String t(String en, String ru) => widget.russian ? ru : en;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.count > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: t('Find in note', 'Найти в заметке'),
                  ),
                  textInputAction: TextInputAction.search,
                  onChanged: widget.onQuery,
                  onSubmitted: (_) => widget.onStep(1),
                ),
              ),
              Text(enabled ? '${widget.index + 1}/${widget.count}' : '0'),
              IconButton(
                tooltip: t('Previous match', 'Предыдущее совпадение'),
                onPressed: enabled ? () => widget.onStep(-1) : null,
                icon: const Icon(Icons.keyboard_arrow_up),
              ),
              IconButton(
                tooltip: t('Next match', 'Следующее совпадение'),
                onPressed: enabled ? () => widget.onStep(1) : null,
                icon: const Icon(Icons.keyboard_arrow_down),
              ),
              IconButton(
                tooltip: t('Show replacement', 'Показать замену'),
                onPressed: () => setState(() => showReplace = !showReplace),
                icon: const Icon(Icons.find_replace),
              ),
              IconButton(
                tooltip: t('Close search', 'Закрыть поиск'),
                onPressed: widget.onClose,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          if (showReplace) ...[
            TextField(
              controller: replacement,
              decoration: InputDecoration(
                isDense: true,
                hintText: t('Replace with', 'Заменить на'),
              ),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: enabled ? () => widget.onReplace(replacement.text, false) : null,
                  child: Text(t('Replace', 'Заменить')),
                ),
                TextButton(
                  onPressed: enabled ? () => widget.onReplace(replacement.text, true) : null,
                  child: Text(t('Replace all', 'Заменить всё')),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    replacement.dispose();
    super.dispose();
  }
}
