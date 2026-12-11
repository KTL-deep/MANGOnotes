import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../data/shortcut_config.dart';
import '../editor.dart';
import '../editor/link_utils.dart';
import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';
import 'theme.dart';

/// Compact floating Quick Note window for Windows (`--quick-note`).
/// Supports Always-on-Top, Esc quick hide, creating new or resuming the last
/// Quick Note, attaching files/images from clipboard, capturing browser links/
/// selections (via clipboard or `folio://quick-note`), and opening in main editor.
class QuickNoteApp extends StatefulWidget {
  final Library lib;
  final String? initialUri;

  const QuickNoteApp({super.key, required this.lib, this.initialUri});

  @override
  State<QuickNoteApp> createState() => _QuickNoteAppState();
}

class _QuickNoteAppState extends State<QuickNoteApp> {
  Library get lib => widget.lib;
  late Note note;
  late bool topMost;
  int _editorRev = 0;

  @override
  void initState() {
    super.initState();
    topMost = lib.quickNoteAlwaysOnTop;
    note = lib.openOrCreateQuickNote();
    lib.addListener(_onLibChanged);
    _syncWindowVisuals();
    if (widget.initialUri != null && widget.initialUri!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyUriPayload(widget.initialUri!);
      });
    }
    Native.channel.setMessageHandler((message) async {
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
              await lib.reloadFromDisk(activeNoteId: note.id);
              final refreshed = lib.notes
                  .where((n) => n.id == note.id && !n.purged)
                  .firstOrNull;
              if (refreshed != null && mounted) {
                setState(() {
                  note = refreshed;
                  _editorRev++;
                });
              }
            case 'quickNoteActivate':
              final forceNew = data['forceNew'] == true;
              final captureClip = data['captureClipboard'] == true;
              final uri = data['uri'] as String?;
              await lib.reloadFromDisk(activeNoteId: note.id);
              if (forceNew) {
                setState(() {
                  note = lib.openOrCreateQuickNote(forceNew: true);
                  _editorRev++;
                });
              }
              if (uri != null && uri.isNotEmpty) {
                await _applyUriPayload(uri);
              } else if (captureClip) {
                await _captureFromBrowserOrClipboard();
              }
            case 'droppedFiles':
              final rawList = data['files'];
              if (mounted && !note.locked && rawList is List) {
                bool added = false;
                for (final item in rawList.whereType<Map>()) {
                  final name = (item['name'] as String?) ?? 'file';
                  final raw = (item['data'] as String?) ?? '';
                  if (raw.isEmpty) continue;
                  note.blocks.add({
                    'id': uid(),
                    'type': 'file',
                    'name': name,
                    'data': raw,
                  });
                  added = true;
                }
                if (added) {
                  lib.changed(note);
                  setState(() => _editorRev++);
                }
              }
          }
        } catch (_) {}
      }
      return '';
    });
  }

  @override
  void dispose() {
    lib.removeListener(_onLibChanged);
    super.dispose();
  }

  void _onLibChanged() {
    _syncWindowVisuals();
    if (mounted) setState(() {});
  }

  void _syncWindowVisuals() {
    final platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    final dark =
        lib.theme == 'dark' || (lib.theme == 'system' && platformDark);
    Native.setWindowTheme(dark: dark);
    Native.setTitle(
      lib.t('Quick Note', 'Быстрая заметка'),
    );
  }

  Future<void> _applyUriPayload(String rawUri) async {
    final parsed = LinkUtils.parseFolioUri(rawUri);
    if (parsed == null || parsed.action != 'quick-note') return;
    if (parsed.title != null &&
        parsed.title!.trim().isNotEmpty &&
        note.title.trim().isEmpty) {
      note.title = parsed.title!.trim();
    }
    if (parsed.url != null && parsed.url!.trim().isNotEmpty) {
      final cleanUrl = LinkUtils.normalizeExternalUrl(parsed.url!);
      final preview = await Native.fetchLinkPreview(cleanUrl);
      note.blocks.add({
        'id': uid(),
        'type': 'link',
        'url': cleanUrl,
        'host': preview['host'] ?? LinkUtils.hostOf(cleanUrl),
        'title': (parsed.title != null && parsed.title!.trim().isNotEmpty)
            ? parsed.title!.trim()
            : (preview['title'] ?? LinkUtils.hostOf(cleanUrl)),
        'description': preview['description'] ?? '',
      });
    }
    if (parsed.text != null && parsed.text!.trim().isNotEmpty) {
      note.blocks.add({
        'id': uid(),
        'type': 'text',
        'text': parsed.text!.trim(),
        'quote': true,
        'marks': <dynamic>[],
      });
    }
    lib.changed(note);
    await lib.flush();
    if (mounted) setState(() => _editorRev++);
  }

  Future<void> _captureFromBrowserOrClipboard() async {
    final ctx = await Native.captureBrowserContext();
    final url = (ctx['url'] as String?)?.trim() ?? '';
    final clipText = (ctx['text'] as String?)?.trim() ?? '';
    final sourceWin = (ctx['sourceWindow'] as String?)?.trim() ?? '';

    if (url.isNotEmpty) {
      final preview = await Native.fetchLinkPreview(url);
      note.blocks.add({
        'id': uid(),
        'type': 'link',
        'url': url,
        'host': preview['host'] ?? LinkUtils.hostOf(url),
        'title': (preview['title'] as String?)?.isNotEmpty == true
            ? preview['title']
            : (sourceWin.isNotEmpty ? sourceWin : LinkUtils.hostOf(url)),
        'description': preview['description'] ?? '',
      });
    }
    if (clipText.isNotEmpty && clipText != url) {
      note.blocks.add({
        'id': uid(),
        'type': 'text',
        'text': clipText,
        'quote': url.isNotEmpty,
        'marks': <dynamic>[],
      });
    }
    if (url.isNotEmpty || clipText.isNotEmpty) {
      lib.changed(note);
      await lib.flush();
      if (mounted) setState(() => _editorRev++);
    }
  }

  Future<void> _pasteClipboardAttachment() async {
    final file = await Native.readClipboardAttachment();
    if (file == null) return;
    note.blocks.add({
      'id': uid(),
      'type': 'file',
      'name': file['name'],
      'data': file['data'],
    });
    lib.changed(note);
    await lib.flush();
    if (mounted) setState(() => _editorRev++);
  }

  Future<void> _toggleTopMost() async {
    final next = !topMost;
    final actual = await Native.setQuickNoteTopMost(next);
    await lib.preference('quickNoteAlwaysOnTop', actual.toString());
    if (mounted) setState(() => topMost = actual);
  }

  Future<void> _hideQuickNote() async {
    await lib.flush();
    await Native.hideQuickNote();
  }

  Future<void> _openInMainEditor() async {
    await lib.flush();
    await Native.focusMainWindow(noteId: note.id);
    await Native.hideQuickNote();
  }

  @override
  Widget build(BuildContext context) {
    final mode = lib.theme == 'dark'
        ? ThemeMode.dark
        : lib.theme == 'light'
        ? ThemeMode.light
        : ThemeMode.system;

    return MaterialApp(
      title: lib.t('Quick Note', 'Быстрая заметка'),
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      locale: Locale(lib.language),
      supportedLocales: const [Locale('en'), Locale('ru')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: FolioTheme.build(dark: false, accentId: lib.accent),
      darkTheme: FolioTheme.build(dark: true, accentId: lib.accent),
      home: Builder(
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _hideQuickNote,
              const PhysicalShortcutActivator(
                LogicalKeyboardKey.keyW,
                physicalKey: PhysicalKeyboardKey.keyW,
                control: true,
              ): _hideQuickNote,
              const PhysicalShortcutActivator(
                LogicalKeyboardKey.keyN,
                physicalKey: PhysicalKeyboardKey.keyN,
                control: true,
              ): () => setState(() {
                    note = lib.openOrCreateQuickNote(forceNew: true);
                    _editorRev++;
                  }),
            },
            child: Scaffold(
              body: SafeArea(
                child: Column(
                  children: [
                    Container(
                      key: const ValueKey('quick-note-header'),
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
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
                          Icon(AppIcons.quickNote, size: 18, color: cs.primary),
                          const SizedBox(width: 5),
                          Text(
                            lib.t('Quick Note', 'Быстрая заметка'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            key: const ValueKey('qn-new-btn'),
                            tooltip: lib.t(
                              'New quick note (Ctrl+N)',
                              'Новая быстрая заметка (Ctrl+N)',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() {
                              note = lib.openOrCreateQuickNote(forceNew: true);
                              _editorRev++;
                            }),
                            icon: const Icon(Icons.note_add_rounded, size: 18),
                          ),
                          IconButton(
                            key: const ValueKey('qn-capture-btn'),
                            tooltip: lib.t(
                              'Add browser link / clipboard quote',
                              'Добавить ссылку / выделение из буфера',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: _captureFromBrowserOrClipboard,
                            icon: const Icon(Icons.add_link_rounded, size: 19),
                          ),
                          IconButton(
                            key: const ValueKey('qn-paste-file-btn'),
                            tooltip: lib.t(
                              'Paste image or file from clipboard',
                              'Вставить изображение или файл из буфера',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: _pasteClipboardAttachment,
                            icon: const Icon(
                              Icons.add_photo_alternate_rounded,
                              size: 18,
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('qn-topmost-btn'),
                            tooltip: lib.t(
                              topMost
                                  ? 'Always on top: ON'
                                  : 'Always on top: OFF',
                              topMost
                                  ? 'Поверх других окон: ВКЛ'
                                  : 'Поверх других окон: ВЫКЛ',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: _toggleTopMost,
                            icon: Icon(
                              AppIcons.pinned,
                              size: 17,
                              color: topMost ? cs.primary : cs.onSurfaceVariant,
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('qn-open-main-btn'),
                            tooltip: lib.t(
                              'Open in main editor',
                              'Открыть в основном редакторе',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: _openInMainEditor,
                            icon: const Icon(Icons.open_in_full_rounded, size: 17),
                          ),
                          IconButton(
                            key: const ValueKey('qn-hide-btn'),
                            tooltip: lib.t('Hide (Esc)', 'Скрыть (Esc)'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _hideQuickNote,
                            icon: const Icon(AppIcons.close, size: 18),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: NoteEditor(
                        key: ValueKey('qn-${note.id}-$_editorRev'),
                        note: note,
                        lib: lib,
                        changed: () => lib.changed(note),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
