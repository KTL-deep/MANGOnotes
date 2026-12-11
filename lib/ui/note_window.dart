import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/shortcut_config.dart';
import '../editor.dart';
import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';
import 'toolbar_config.dart';

/// Dedicated secondary window showing a single note independently.
class NoteWindowScreen extends StatefulWidget {
  final Library lib;
  final String noteId;

  const NoteWindowScreen({
    super.key,
    required this.lib,
    required this.noteId,
  });

  @override
  State<NoteWindowScreen> createState() => _NoteWindowScreenState();
}

class _NoteWindowScreenState extends State<NoteWindowScreen>
    with WidgetsBindingObserver {
  Library get lib => widget.lib;
  bool isFullscreen = false;
  final GlobalKey<NoteEditorState> _editorKey = GlobalKey<NoteEditorState>();

  Note? get note =>
      lib.notes.where((n) => n.id == widget.noteId && !n.purged).firstOrNull;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Native.channel.setMessageHandler(_handleHostMessage);
    _syncTitle();
  }

  Future<String> _handleHostMessage(String? message) async {
    if (message == 'closing') {
      await lib.flush();
      if (lib.saveFailed) await lib.retrySaving();
      return lib.saveFailed ? 'failed' : 'ready';
    }
    if (message != null && message.startsWith('{')) {
      try {
        final data = jsonDecode(message) as Map<String, dynamic>;
        switch (data['event']) {
          case 'closing':
            await lib.flush();
            if (lib.saveFailed) await lib.retrySaving();
            await Native.tryCall('closeReply', {'ready': !lib.saveFailed});
            return lib.saveFailed ? 'failed' : 'ready';
          case 'reload':
            await lib.reloadFromDisk(activeNoteId: widget.noteId);
            _syncTitle();
          case 'fullscreenChanged':
            if (mounted) {
              setState(() => isFullscreen = data['value'] == true);
            }
          case 'droppedFiles':
            final n = note;
            final rawList = data['files'];
            if (mounted && n != null && !n.locked && rawList is List) {
              bool added = false;
              for (final item in rawList.whereType<Map>()) {
                final name = (item['name'] as String?) ?? 'file';
                final raw = (item['data'] as String?) ?? '';
                if (raw.isEmpty) continue;
                n.blocks.add({
                  'id': uid(),
                  'type': 'file',
                  'name': name,
                  'data': raw,
                });
                added = true;
              }
              if (added) {
                lib.changed(n);
                setState(() {});
              }
            }
        }
      } catch (_) {}
    }
    return '';
  }

  void _syncTitle() {
    final n = note;
    final title = n == null
        ? lib.t('Notes', 'Заметки')
        : n.locked
            ? lib.t('Protected note', 'Защищённая заметка')
            : n.title.trim().isEmpty
                ? lib.t('New Note', 'Новая заметка')
                : n.title.trim();
    Native.setTitle(title);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Native.busy &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      lib.lockAll().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _toggleFullscreen() async {
    final next = await Native.toggleFullscreen();
    if (mounted) setState(() => isFullscreen = next);
  }

  void _error(Object e) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _guard(Future<void> Function() task) async {
    try {
      await task();
    } catch (e) {
      _error(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final n = note;
    return CallbackShortcuts(
      bindings: {
        const PhysicalShortcutActivator(
          LogicalKeyboardKey.keyW,
          physicalKey: PhysicalKeyboardKey.keyW,
          control: true,
        ): () => Native.closeWindow(),
        const PhysicalShortcutActivator(
          LogicalKeyboardKey.digit0,
          physicalKey: PhysicalKeyboardKey.digit0,
          control: true,
        ): () => Native.focusMainWindow(),
        const PhysicalShortcutActivator(
          LogicalKeyboardKey.keyF,
          physicalKey: PhysicalKeyboardKey.keyF,
          control: true,
        ): () => _editorKey.currentState?.openFindBar(),
        const SingleActivator(LogicalKeyboardKey.f11): _toggleFullscreen,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_editorKey.currentState?.isFindOpen == true) {
            _editorKey.currentState?.closeFindBar();
          } else if (isFullscreen) {
            Native.toggleFullscreen(enabled: false);
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    border: Border(
                      bottom: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: .55),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: lib.t(
                          'Main window (Ctrl+0)',
                          'Главное окно (Ctrl+0)',
                        ),
                        onPressed: () => Native.focusMainWindow(),
                        icon: const FolioIcon(FolioGlyph.sidebar, size: 18),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          n == null
                              ? lib.t('Note removed', 'Заметка удалена')
                              : n.folder == 'notes'
                                  ? lib.t('All Notes', 'Все заметки')
                                  : lib.folders
                                          .where((f) => f.id == n.folder && !f.removed)
                                          .firstOrNull
                                          ?.name ??
                                      lib.t('All Notes', 'Все заметки'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (lib.saving)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(
                            lib.t('Saving…', 'Сохранение…'),
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (n != null && n.deleted == null)
                        PopupMenuButton<String>(
                          tooltip: lib.t('More actions', 'Ещё'),
                          icon: const Icon(AppIcons.more, size: 20),
                          onSelected: (v) async {
                            switch (v) {
                              case 'pin':
                                n.pinned = !n.pinned;
                                lib.changed(n);
                              case 'toolbar':
                                await showCustomizeToolbarDialog(context, lib);
                              case 'fullscreen':
                                await _toggleFullscreen();
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'pin',
                              child: Row(
                                children: [
                                  Icon(
                                    AppIcons.pinned,
                                    size: 18,
                                    color: n.pinned
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    lib.t(
                                      n.pinned ? 'Unpin' : 'Pin note',
                                      n.pinned ? 'Открепить' : 'Закрепить',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'toolbar',
                              child: Row(
                                children: [
                                  const FolioIcon(FolioGlyph.sliders, size: 17),
                                  const SizedBox(width: 10),
                                  Text(
                                    lib.t(
                                      'Customize toolbar',
                                      'Настроить панель инструментов',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'fullscreen',
                              child: Row(
                                children: [
                                  FolioIcon(
                                    isFullscreen
                                        ? FolioGlyph.exitFullscreen
                                        : FolioGlyph.fullscreen,
                                    size: 17,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    lib.t(
                                      isFullscreen
                                          ? 'Exit fullscreen (F11)'
                                          : 'Fullscreen (F11)',
                                      isFullscreen
                                          ? 'Выйти из полного экрана (F11)'
                                          : 'Полноэкранный режим (F11)',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: n == null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                lib.t(
                                  'This note is no longer available.',
                                  'Эта заметка больше недоступна.',
                                ),
                                style: TextStyle(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: 16),
                              FilledButton(
                                onPressed: () => Native.closeWindow(),
                                child: Text(lib.t('Close window', 'Закрыть окно')),
                              ),
                            ],
                          ),
                        )
                      : n.locked && !lib.unlocked.contains(n.id)
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.lock_outline_rounded,
                                    size: 42,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    lib.t('Protected note', 'Защищённая заметка'),
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  FilledButton.icon(
                                    onPressed: () => _guard(() => lib.unlock(n)),
                                    icon: const Icon(Icons.fingerprint),
                                    label: Text(
                                      lib.t('Unlock note', 'Открыть заметку'),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : AbsorbPointer(
                              absorbing: n.deleted != null,
                              child: NoteEditor(
                                key: _editorKey,
                                note: n,
                                lib: lib,
                                changed: () {
                                  lib.changed(n);
                                  _syncTitle();
                                },
                                isFullscreen: isFullscreen,
                                onPin: () {
                                  n.pinned = !n.pinned;
                                  lib.changed(n);
                                },
                                onToggleFullscreen: _toggleFullscreen,
                                onCustomizeToolbar: () =>
                                    showCustomizeToolbarDialog(context, lib),
                              ),
                            ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
