import 'package:flutter/material.dart';
import '../library.dart';

class ToolbarActionMeta {
  final String id;
  final IconData icon;
  final String en;
  final String ru;
  final String? shortcut;

  const ToolbarActionMeta({
    required this.id,
    required this.icon,
    required this.en,
    required this.ru,
    this.shortcut,
  });

  String label(Library lib) => lib.t(en, ru);
  String tooltip(Library lib) =>
      shortcut == null ? label(lib) : '${label(lib)} ($shortcut)';
}

class ToolbarCatalog {
  static const List<ToolbarActionMeta> items = [
    ToolbarActionMeta(
      id: 'table',
      icon: Icons.table_chart_outlined,
      en: 'Add table',
      ru: 'Добавить таблицу',
      shortcut: 'Ctrl+Alt+T',
    ),
    ToolbarActionMeta(
      id: 'format',
      icon: Icons.text_fields,
      en: 'Formatting',
      ru: 'Форматирование',
    ),
    ToolbarActionMeta(
      id: 'checklist',
      icon: Icons.check_circle_outline,
      en: 'Add checklist item',
      ru: 'Добавить задачу',
      shortcut: 'Ctrl+Shift+L',
    ),
    ToolbarActionMeta(
      id: 'attach',
      icon: Icons.attach_file,
      en: 'Attach a file',
      ru: 'Прикрепить файл',
      shortcut: 'Ctrl+Shift+A',
    ),
    ToolbarActionMeta(
      id: 'draw',
      icon: Icons.draw_outlined,
      en: 'Draw',
      ru: 'Рисовать',
    ),
    ToolbarActionMeta(
      id: 'undo',
      icon: Icons.undo,
      en: 'Undo',
      ru: 'Отменить',
      shortcut: 'Ctrl+Z',
    ),
    ToolbarActionMeta(
      id: 'redo',
      icon: Icons.redo,
      en: 'Redo',
      ru: 'Повторить',
      shortcut: 'Ctrl+Y',
    ),
    ToolbarActionMeta(
      id: 'pin',
      icon: Icons.push_pin_outlined,
      en: 'Pin note',
      ru: 'Закрепить',
    ),
    ToolbarActionMeta(
      id: 'move',
      icon: Icons.drive_file_move_outline,
      en: 'Move to folder',
      ru: 'Переместить в папку',
    ),
    ToolbarActionMeta(
      id: 'lock',
      icon: Icons.lock_outline,
      en: 'Note protection',
      ru: 'Защита заметки',
    ),
    ToolbarActionMeta(
      id: 'duplicate',
      icon: Icons.copy_outlined,
      en: 'Duplicate',
      ru: 'Дублировать',
      shortcut: 'Ctrl+D',
    ),
    ToolbarActionMeta(
      id: 'popout',
      icon: Icons.open_in_new,
      en: 'Open in new window',
      ru: 'Открыть в новом окне',
    ),
    ToolbarActionMeta(
      id: 'fullscreen',
      icon: Icons.fullscreen,
      en: 'Fullscreen',
      ru: 'Полноэкранный режим',
      shortcut: 'F11',
    ),
    ToolbarActionMeta(
      id: 'hide_keyboard',
      icon: Icons.keyboard_hide_outlined,
      en: 'Done',
      ru: 'Готово',
    ),
  ];

  static ToolbarActionMeta? byId(String id) =>
      items.where((i) => i.id == id).firstOrNull;
}

Future<void> showCustomizeToolbarDialog(BuildContext context, Library lib) async {
  // Ordered list of all items: enabled items first in saved order, then disabled items.
  final enabled = lib.toolbarItems.toSet();
  final ordered = <String>[
    ...lib.toolbarItems,
    for (final meta in ToolbarCatalog.items)
      if (!enabled.contains(meta.id)) meta.id,
  ];

  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) {
        final cs = Theme.of(context).colorScheme;
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.tune, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  lib.t('Customize Toolbar', 'Настройка панели инструментов'),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 440,
            height: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  lib.t(
                    'Choose which controls appear in the editor toolbar and drag to reorder them.',
                    'Выберите кнопки панели инструментов редактора и перетащите для изменения порядка.',
                  ),
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    itemCount: ordered.length,
                    onReorderItem: (oldIndex, newIndex) {
                      setDialogState(() {
                        final item = ordered.removeAt(oldIndex);
                        ordered.insert(newIndex, item);
                      });
                    },
                    itemBuilder: (context, index) {
                      final id = ordered[index];
                      final meta = ToolbarCatalog.byId(id)!;
                      final isOn = enabled.contains(id);
                      return Material(
                        key: ValueKey('tb-cfg-$id'),
                        color: Colors.transparent,
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                          ),
                          leading: Checkbox(
                            value: isOn,
                            onChanged: (v) {
                              setDialogState(() {
                                if (v == true) {
                                  enabled.add(id);
                                } else if (enabled.length > 1) {
                                  enabled.remove(id);
                                }
                              });
                            },
                          ),
                          title: Row(
                            children: [
                              Icon(
                                meta.icon,
                                size: 18,
                                color: isOn ? cs.primary : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  meta.label(lib),
                                  style: TextStyle(
                                    color: isOn
                                        ? cs.onSurface
                                        : cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: lib.t('Move up', 'Выше'),
                                onPressed: index == 0
                                    ? null
                                    : () => setDialogState(() {
                                        final item = ordered.removeAt(index);
                                        ordered.insert(index - 1, item);
                                      }),
                                icon: const Icon(Icons.arrow_upward, size: 16),
                              ),
                              IconButton(
                                tooltip: lib.t('Move down', 'Ниже'),
                                onPressed: index == ordered.length - 1
                                    ? null
                                    : () => setDialogState(() {
                                        final item = ordered.removeAt(index);
                                        ordered.insert(index + 1, item);
                                      }),
                                icon: const Icon(
                                  Icons.arrow_downward,
                                  size: 16,
                                ),
                              ),
                              ReorderableDragStartListener(
                                index: index,
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(Icons.drag_handle, size: 18),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setDialogState(() {
                  enabled
                    ..clear()
                    ..addAll(Library.defaultToolbarIds);
                  ordered
                    ..clear()
                    ..addAll(Library.defaultToolbarIds)
                    ..addAll(
                      ToolbarCatalog.items
                          .map((m) => m.id)
                          .where((id) => !enabled.contains(id)),
                    );
                });
              },
              child: Text(lib.t('Reset defaults', 'Сбросить')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(lib.t('Cancel', 'Отмена')),
            ),
            FilledButton(
              onPressed: () async {
                final result = ordered.where(enabled.contains).toList();
                await lib.setToolbarItems(result);
                if (context.mounted) Navigator.pop(context);
              },
              child: Text(lib.t('Save', 'Сохранить')),
            ),
          ],
        );
      },
    ),
  );
}
