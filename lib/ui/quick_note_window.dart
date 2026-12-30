import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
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
import 'tag_pill.dart';
import 'theme.dart';

/// Compact floating Quick Note window for Windows (`--quick-note`).
/// Supports Always-on-Top, Esc quick hide, creating new or resuming the last
/// Quick Note, attaching files/images from clipboard, capturing browser links/
/// selections (via clipboard or `folio://quick-note`), and opening in main editor.
class QuickNoteApp extends StatefulWidget {
  final Library lib;
  final String? initialUri;
  final Future<Map<String, dynamic>> Function(String) fetchPreview;

  const QuickNoteApp({
    super.key,
    required this.lib,
    this.initialUri,
    this.fetchPreview = Native.fetchLinkPreview,
  });

  @override
  State<QuickNoteApp> createState() => _QuickNoteAppState();
}

class _QuickNoteAppState extends State<QuickNoteApp> {
  Library get lib => widget.lib;
  late Note note;
  late bool topMost;
  int _editorRev = 0;
  final _messages = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    topMost = lib.quickNoteAlwaysOnTop;
    note = lib.openOrCreateQuickNote();
    lib.ensureNoteAttachmentsLoaded(note);
    lib.addListener(_onLibChanged);
    _syncWindowVisuals();
    if (widget.initialUri != null && widget.initialUri!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyUriPayload(widget.initialUri!);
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
            case 'quickNoteHideRequested':
              final token = data['token'];
              if (token is! String || token.isEmpty) return 'failed';
              final ready = await _flushForHide();
              await Native.tryCall('quickNoteHideReply', {
                'token':token, 'ready':ready,
              });
              return ready ? 'ready' : 'failed';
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
              if (!await _flushForHide()) return 'failed';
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
    await _saveCapture(
      note,
      url: parsed.url?.trim() ?? '',
      text: parsed.text?.trim() ?? '',
      title: parsed.title?.trim() ?? '',
      useExplicitTitle: true,
    );
  }

  Future<void> _captureFromBrowserOrClipboard() async {
    final target = note;
    final ctx = await Native.captureBrowserContext();
    if (!mounted) return;
    await _saveCapture(
      target,
      url: (ctx['url'] as String?)?.trim() ?? '',
      text: (ctx['text'] as String?)?.trim() ?? '',
      title: (ctx['sourceWindow'] as String?)?.trim() ?? '',
    );
  }

  Future<void> _saveCapture(
    Note target, {
    required String url,
    required String text,
    required String title,
    bool useExplicitTitle = false,
  }) async {
    if (!mounted || !_isActiveNote(target)) return;
    final useNoteTitle = useExplicitTitle && title.isNotEmpty &&
        target.title.trim().isEmpty;
    final cleanUrl = url.isEmpty ? '' : LinkUtils.normalizeExternalUrl(url);
    final includeText = text.isNotEmpty && (useExplicitTitle || text != url);
    if (!useNoteTitle && cleanUrl.isEmpty && !includeText) return;
    if (useNoteTitle) target.title = title;

    Map<String, dynamic>? card;
    if (cleanUrl.isNotEmpty) {
      final host = LinkUtils.hostOf(cleanUrl);
      card = {
        'id': uid(),
        'type': 'link',
        'url': cleanUrl,
        'host': host,
        'title': title.isEmpty ? host : title,
        'description': '',
      };
      target.blocks.add(card);
    }
    if (includeText) {
      target.blocks.add({
        'id': uid(),
        'type': 'text',
        'text': text,
        'quote': useExplicitTitle || cleanUrl.isNotEmpty,
        'marks': <dynamic>[],
      });
    }
    final original = card == null ? null : Map<String, dynamic>.of(card);
    lib.changed(target);
    if (identical(note, target)) setState(() => _editorRev++);
    await lib.flush();
    if (!mounted || original == null || card == null || lib.saveFailed) return;

    // Enrich only the untouched original card, after the capture is on disk.
    // Never reopen the editor or alter a selection for a cosmetic update.
    unawaited(_enrichCapture(
      target,
      card,
      original,
      keepTitle: useExplicitTitle && title.isNotEmpty,
    ));
  }

  bool _isActiveNote(Note target) => !target.purged &&
      target.deleted == null && !target.locked && lib.notes.contains(target);

  Future<void> _enrichCapture(
    Note target,
    Map<String, dynamic> card,
    Map<String, dynamic> original, {
    required bool keepTitle,
  }) async {
    final url = original['url'] as String;
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return;
    final Map<String, dynamic> preview;
    try {
      preview = await widget.fetchPreview(url);
    } catch (_) {
      return;
    }
    if (!mounted || !_isActiveNote(target) ||
        !target.blocks.contains(card) || !mapEquals(card, original)) return;
    var changed = false;
    for (final key in ['host', 'title', 'description']) {
      if (key == 'title' && keepTitle) continue;
      final value = preview[key];
      if (value is String && value.trim().isNotEmpty && value != card[key]) {
        card[key] = value;
        changed = true;
      }
    }
    if (changed) lib.changed(target);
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

  Future<bool> _flushForHide() async {
    var ready=false;
    try {
      await lib.flush();
      if (lib.saveFailed) await lib.retrySaving();
      ready=!lib.saveFailed;
    } catch (_) { /* Keep the editable draft open. */ }
    if (!ready && mounted) {
      _messages.currentState?.showSnackBar(SnackBar(
        content:Text(lib.t('Could not save the note. It remains open.',
            'Не удалось сохранить заметку. Она осталась открыта.')),
      ));
    }
    return ready;
  }

  Future<void> _hideQuickNote() async {
    if (await _flushForHide()) await Native.hideQuickNote();
  }

  Future<void> _openInMainEditor() async {
    if (!await _flushForHide()) return;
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
      scaffoldMessengerKey: _messages,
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
      builder: (context, child) => TagColorScope(
        lib: lib,
        child: Shortcuts(
          shortcuts: kPhysicalTextEditingShortcuts,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: Builder(
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          // Narrow or high-DPI floating windows must also keep every header
          // action reachable; trim only the title and pointer button hitboxes.
          final narrow = MediaQuery.sizeOf(context).width < 380;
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
            child: Focus(
              autofocus: true,
              skipTraversal: true,
              child: Scaffold(body: SafeArea(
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
                      child: IconButtonTheme(
                        data: IconButtonThemeData(style: narrow ? IconButton.styleFrom(
                          minimumSize: Size.zero,
                          fixedSize: const Size(28, 32),
                          maximumSize: const Size(28, 32),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ) : Theme.of(context).iconButtonTheme.style),
                        child: Row(
                        children: [
                          Icon(AppIcons.quickNote, size: 18, color: cs.primary),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              lib.t('Quick Note', 'Быстрая заметка'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('qn-new-btn'),
                            tooltip: lib.t(
                              'New quick note',
                              'Новая быстрая заметка',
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
                            tooltip: lib.t('Hide', 'Скрыть'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _hideQuickNote,
                            icon: const Icon(AppIcons.close, size: 18),
                          ),
                        ],
                      ),
                      ),
                    ),
                    Expanded(
                      child: NoteEditor(
                        key: ValueKey('qn-${note.id}-$_editorRev'),
                        note: note,
                        lib: lib,
                        changed: () => lib.changed(note),
                        compactToolbar: true,
                      ),
                    ),
                  ],
                ),
              )),
            ),
          );
        },
      ),
    );
  }
}
