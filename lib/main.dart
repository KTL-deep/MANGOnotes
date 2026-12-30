import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'data/collaboration_api.dart';
import 'data/google_drive_api.dart' show mangoDriveQaMode;
import 'data/image_cache.dart';
import 'data/search_query.dart';
import 'data/release_update_checker.dart';
import 'data/automatic_update_controller.dart';
import 'data/native_automatic_update_backend.dart';
import 'data/note_grouping.dart';
import 'ui/note_grouping_dialog.dart';
import 'ui/search_highlight.dart';
import 'data/note_collaboration.dart';
import 'data/notes_backup.dart';
import 'data/shortcut_config.dart';
import 'data/smart_folder_rules.dart';
import 'editor.dart';
import 'editor/link_utils.dart';
import 'io/markdown_importer.dart';
import 'io/note_exporter.dart';
import 'library.dart';
import 'models.dart';
import 'platform.dart';
import 'ui/attachments_view.dart';
import 'ui/backup_import_dialog.dart';
import 'ui/collaboration_dialog.dart';
import 'ui/focus_workspace.dart';
import 'ui/hold_move_draggable.dart';
import 'ui/icons.dart';
import 'ui/mobile_nav_stack.dart';
import 'ui/mobile_new_folder_sheet.dart';
import 'ui/motion.dart';
import 'ui/note_window.dart';
import 'ui/quick_note_window.dart';
import 'ui/share_link_sheet.dart';
import 'ui/smart_folder_dialog.dart';
import 'ui/split_divider.dart';
import 'ui/swipeable_note_tile.dart';
import 'ui/system_folders_motion.dart';
import 'ui/tag_color_picker.dart';
import 'ui/tag_pill.dart';
import 'ui/compact_settings_switch.dart';
import 'ui/centered_update_notice.dart';
import 'ui/optional_transcription.dart';
import 'ui/theme.dart';
import 'ui/custom_accent_dialog.dart';
import 'data/accent_color.dart';
import 'ui/webdav_settings.dart';
import 'ui/sync_provider_choice.dart';
import 'ui/screen_capture_policy.dart';
import 'ui/voice_note.dart';
import 'ui/voice_capture.dart';

final captureKey = GlobalKey();
const String kAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.13.0',
);
void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache
    ..maximumSize = 128
    ..maximumSizeBytes = 32 * 1024 * 1024;
  final captureIndex = args.indexOf('--screenshot');
  final dataIndex = args.indexOf('--data-dir');
  final noteIndex = args.indexOf('--note');
  final noteWindowId =
      noteIndex >= 0 && noteIndex + 1 < args.length ? args[noteIndex + 1] : null;
  final isQuickNote = args.contains('--quick-note');
  final uriIndex = args.indexOf('--uri');
  final launchUri =
      uriIndex >= 0 && uriIndex + 1 < args.length ? args[uriIndex + 1] : null;
  final lib = Library();
  String? error;
  try {
    await lib.open(
      directory: dataIndex >= 0 && dataIndex + 1 < args.length
          ? args[dataIndex + 1]
          : captureIndex >= 0 && captureIndex + 1 < args.length
          ? '${File(args[captureIndex + 1]).parent.path}/screenshot-library'
          : null,
    );
    if (Platform.isWindows && !isQuickNote && noteWindowId == null) {
      await lib.syncQuickNoteHostSettings();
    }
  } catch (e) {
    error = e.toString();
  }
  Native.channel.setMessageHandler((message) async {
    if (message == 'closing' ||
        (message != null && message.contains('"event":"closing"'))) {
      await lib.flush();
      if (lib.saveFailed) await lib.retrySaving();
      await Native.tryCall('closeReply', {'ready': !lib.saveFailed});
      return lib.saveFailed ? 'failed' : 'ready';
    }
    return '';
  });
  if (isQuickNote && error == null) {
    runApp(QuickNoteApp(lib: lib, initialUri: launchUri));
    return;
  }
  runApp(
    Folio(
      lib: lib,
      error: error,
      noteWindowId: noteWindowId,
      enableReleaseChecks: (Platform.isWindows || Platform.isAndroid) &&
          !args.contains('--qa') && !args.contains('--secondary-qa') &&
          captureIndex < 0 && !mangoDriveQaMode,
      initialDirectory: dataIndex >= 0 && dataIndex + 1 < args.length
          ? args[dataIndex + 1]
          : captureIndex >= 0 && captureIndex + 1 < args.length
          ? '${File(args[captureIndex + 1]).parent.path}/screenshot-library'
          : null,
    ),
  );
  final index = args.indexOf('--screenshot');
  if (index >= 0 && index + 1 < args.length) {
    int frames = 0;
    void frame(Duration d) {
      if (++frames < 120) {
        WidgetsBinding.instance.addPostFrameCallback(frame);
        WidgetsBinding.instance.scheduleFrame();
        return;
      }
      Future<void>(() async {
        try {
          final boundary =
              captureKey.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 1.5);
          final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
          final f = File(args[index + 1]);
          await f.parent.create(recursive: true);
          await f.writeAsBytes(bytes!.buffer.asUint8List());
          await lib.flush();
          await Native.call('quit');
        } catch (e) {
          stderr.writeln(e);
          exit(1);
        }
      });
    }

    WidgetsBinding.instance.addPostFrameCallback(frame);
    WidgetsBinding.instance.scheduleFrame();
  }
}

class Folio extends StatefulWidget {
  final Library lib;
  final String? error;
  final String? noteWindowId;
  final String? initialDirectory;
  final bool enableReleaseChecks;
  const Folio({
    super.key,
    required this.lib,
    this.error,
    this.noteWindowId,
    this.initialDirectory,
    this.enableReleaseChecks = false,
  });
  @override
  State<Folio> createState() => _FolioState();
}

class _FolioState extends State<Folio> {
  bool? _lastDarkChrome;
  String? _openError;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _openError = widget.error;
  }

  Future<void> _retryOpen({String? overrideDirectory}) async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      widget.lib.db.close();
      widget.lib.notes.clear();
      widget.lib.folders.clear();
      await widget.lib.open(
        directory: overrideDirectory ?? widget.initialDirectory,
      );
      if (mounted) {
        setState(() {
          _openError = null;
          _retrying = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _openError = e.toString();
          _retrying = false;
        });
      }
    }
  }

  void _syncNativeChrome(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    if (_lastDarkChrome == dark) return;
    _lastDarkChrome = dark;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Native.setWindowTheme(dark: dark);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.lib,
    builder: (context, _) => RepaintBoundary(
      key: captureKey,
      child: MaterialApp(
        title: mangoDriveQaMode?'MANGOnotes Test':widget.lib.t('Notes', 'Заметки'),
        debugShowCheckedModeBanner: false,
        locale: Locale(widget.lib.language),
        supportedLocales: const [Locale('en'), Locale('ru')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        themeMode: widget.lib.theme == 'dark'
            ? ThemeMode.dark
            : widget.lib.theme == 'system'
            ? ThemeMode.system
            : ThemeMode.light,
        theme: FolioTheme.build(dark: false, accentId: widget.lib.accent),
        darkTheme: FolioTheme.build(dark: true, accentId: widget.lib.accent),
        builder: (context, child) {
          _syncNativeChrome(Theme.of(context).brightness);
          return TagColorScope(
            lib: widget.lib,
            child: Shortcuts(
              shortcuts: kPhysicalTextEditingShortcuts,
              child: mangoDriveQaMode ? Banner(
                message:'MANGOnotes Test',location:BannerLocation.topEnd,
                child:child??const SizedBox.shrink(),
              ) : child ?? const SizedBox.shrink(),
            ),
          );
        },
        home: _openError != null
            ? ScreenCapturePolicy(protectedNote: false, child: Scaffold(
                body: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Could not open your local library / Не удалось открыть локальную библиотеку',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SelectableText(_openError!),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 12,
                            runSpacing: 10,
                            children: [
                              FilledButton.icon(
                                onPressed: _retrying ? null : () => _retryOpen(),
                                icon: const Icon(Icons.refresh, size: 18),
                                label: const Text('Retry / Повторить'),
                              ),
                              if (Platform.isWindows)
                                OutlinedButton.icon(
                                  onPressed: _retrying
                                      ? null
                                      : () async {
                                          final pDir =
                                              await Native.portableDirectory();
                                          if (pDir != null) {
                                            await _retryOpen(
                                              overrideDirectory: pDir,
                                            );
                                          }
                                        },
                                  icon: const Icon(Icons.folder_open, size: 18),
                                  label: const Text(
                                    'Open portable folder / Открыть portable-папку',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ))
            : widget.noteWindowId != null
            ? NoteWindowScreen(lib: widget.lib, noteId: widget.noteWindowId!)
            : IosSheetScaleScope(child: Home(lib: widget.lib,
                enableReleaseChecks: widget.enableReleaseChecks)),
      ),
    ),
  );
}

class Home extends StatefulWidget {
  final Library lib;
  final VoiceAudioBackend? voiceCaptureBackend;
  final bool enableReleaseChecks;
  final ReleaseUpdateChecker? updateChecker;
  final Duration releaseStartupDelay;
  final AutomaticUpdateController? automaticUpdateController;
  const Home({super.key, required this.lib, this.voiceCaptureBackend,
    this.enableReleaseChecks = false, this.updateChecker, this.automaticUpdateController,
    this.releaseStartupDelay=const Duration(seconds:5)});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  static const double _phoneBreakpoint = 600.0;
  static const double _wideBreakpoint = 800.0;

  Library get lib => widget.lib;
  late final ReleaseUpdateChecker? _releaseChecker;
  late final AutomaticUpdateController? _automaticUpdater;
  final _shownUpdateVersions=<String>{};
  Timer? _noticeTimer, _releaseStartupTimer;
  bool _releaseDelayElapsed=false,_releaseDiscoveryStarted=false;
  void _startReleaseDiscoveryWhenReady() {
    if(!mounted||!_releaseDelayElapsed||_releaseDiscoveryStarted||!_voiceForeground)return;
    final lifecycle=WidgetsBinding.instance.lifecycleState;
    if(lifecycle!=null&&lifecycle!=AppLifecycleState.resumed)return;
    _releaseDiscoveryStarted=true;
    final checker=_releaseChecker;if(checker!=null)unawaited(checker.start());
  }
  bool _noticeOpen=false;
  bool _noticeQueued=false;
  bool get _updateNoticeSafe {
    if(!mounted || !_voiceForeground || !_updateActivityIdle ||
        _updateHandoffActive || _focusActive || selected?.locked==true ||
        lib.saving || lib.saveFailed || lib.syncing || lib.changingSyncProvider ||
        lib.syncPending || ModalRoute.of(context)?.isCurrent!=true ||
        MediaQuery.viewInsetsOf(context).bottom>0)return false;
    final lifecycle=WidgetsBinding.instance.lifecycleState;
    if(lifecycle!=null && lifecycle!=AppLifecycleState.resumed)return false;
    final node=FocusManager.instance.primaryFocus;
    if(node?.context?.widget is EditableText || node?.context?.findAncestorWidgetOfExactType<EditableText>()!=null)return false;
    return !(editor.currentState?.controllers.values.any((c)=>
        c.value.isComposingRangeValid&&!c.value.composing.isCollapsed)??false);
  }

  void _scheduleUpdateNotice() {
    final release=_releaseChecker?.notice;
    if(!mounted || release==null||_shownUpdateVersions.contains(release.version.toString())||_noticeOpen||_noticeQueued)return;
    _noticeQueued=true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _noticeQueued=false;
      if(!mounted)return;
      unawaited(_showUpdateNotice());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _showUpdateNotice() async {
    final release=_releaseChecker?.notice;
    if(!mounted||release==null||_noticeOpen||_shownUpdateVersions.contains(release.version.toString()))return;
    if(!_updateNoticeSafe) {
      _noticeTimer??=Timer(const Duration(seconds:2),() {
        _noticeTimer=null;
        _scheduleUpdateNotice();
      });
      return;
    }
    _noticeTimer?.cancel();
    _noticeTimer=null;
    _noticeOpen=true;
    _shownUpdateVersions.add(release.version.toString());
    var deferred=false;
    void defer() {
      if(deferred)return;
      deferred=true;
      final auto=_automaticUpdater;
      if(auto!=null)unawaited(auto.deferSession(release));
    }
    try {
      final accepted=await showDialog<bool>(context:context,
        builder:(_)=>CenteredUpdateNotice(release:release,t:lib.t,automatic:_automaticUpdater,onLater:defer,
        onUpdate:()async {
          final auto=_automaticUpdater;
          if(auto!=null && auto.manualOnly && auto.initialized && auto.supported && !auto.revocationUncertain && !auto.enabled && auto.phase!=AutomaticUpdatePhase.failed) {
            if(!_updateActivityIdle||lib.saving||lib.saveFailed||lib.syncing||selected?.locked==true)return false;
            await auto.authorizeManual(release);
            return false;
          }
          return true;
        }));
      if(mounted) {
        if(accepted==true) await _applyNoticeUpdate(release);
        else defer();
      }
    } finally {
      _noticeOpen=false;
      if(mounted)_scheduleUpdateNotice();
    }
  }

  Future<void> _applyNoticeUpdate(OfficialRelease release) async {
    final auto=_automaticUpdater;
    if(auto!=null && auto.manualOnly && auto.enabled &&
        auto.release?.version.compareTo(release.version)==0) {
      if(auto.androidReady) {
        await auto.requestAndroidInstall();
        if(mounted && auto.installResult!=AutomaticInstallResult.launched) {
          // Explicit failed/permission handoff can be retried from the same
          // dialog; no automatic installation attempt on resume.
          _shownUpdateVersions.remove(release.version.toString());
        }
        return;
      }
      if(auto.phase==AutomaticUpdatePhase.ready && auto.kind!=AutomaticUpdateKind.androidArm64)return;
      await auto.cancel();
    }
    await _openOfficialRelease(release);
  }

  bool _updateHandoffActive = false;
  DialogRoute<void>? _updateHandoffRoute;
  Timer? _updateHandoffPoll;
  final _deferredUpdateIntents = <Map<String, dynamic>>[];

  bool get _updateActivityIdle => !Native.busy &&
      _workspaceVoice.phase == VoiceCapturePhase.idle && !_voiceWidgetOpen &&
      !_voicePersisting && !_voiceFinishing;

  Future<bool> _beginUpdateHandoff({required bool showBarrier}) async {
    if (!mounted || _updateHandoffActive || !_updateActivityIdle ||
        (!showBarrier && ModalRoute.of(context)?.isCurrent != true) ||
        !lib.beginUpdateHandoff()) return false;
    _updateHandoffActive = true;
    var ready = false;
    try {
      if (showBarrier) {
        final nav = Navigator.of(context, rootNavigator: true);
        final route = DialogRoute<void>(context: context,
          barrierDismissible: false,
          builder: (_) => PopScope(canPop: false, child: AlertDialog(
            content: Row(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 14),
              Flexible(child: Text(lib.t('Preparing verified update...', 'Подготовка проверенного обновления...'))),
            ]),
          )),
        );
        _updateHandoffRoute = route;
        unawaited(nav.push(route));
      }
      if (!await _collaboration.beginUpdateHandoff()) return false;
      await lib.flush().timeout(const Duration(seconds: 8));
      ready = mounted && _deferredUpdateIntents.isEmpty && _updateActivityIdle && !lib.saveFailed &&
          !lib.saving && !lib.syncing && !lib.changingSyncProvider &&
          !lib.syncPending && !lib.hasUnsyncedSyncChanges;
      return ready;
    } catch (_) {
      return false;
    } finally {
      if (!ready) _releaseUpdateHandoff();
    }
  }

  Future<void> _endAndroidUpdateHandoff(bool launched) async {
    if (!launched) { _releaseUpdateHandoff(); return; }
    // Keep the modal and data gates until the OS installer is dismissed. No
    // installation or permission is granted by the app; the OS owns consent.
    _updateHandoffPoll?.cancel();
    _updateHandoffPoll = Timer.periodic(const Duration(milliseconds: 750), (_) {
      if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      unawaited(_pollUpdateHandoff());
    });
    await _pollUpdateHandoff();
  }

  bool _updatePendingCheck = false;
  Future<void> _pollUpdateHandoff() async {
    if (!_updateHandoffActive || _updateHandoffPoll == null || _updatePendingCheck ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    _updatePendingCheck = true;
    try {
      if (await Native.call('androidUpdateInstallerPending') == false) _releaseUpdateHandoff();
    } catch (_) {} finally { _updatePendingCheck = false; }
  }

  void _releaseUpdateHandoff() {
    _updateHandoffPoll?.cancel();
    _updateHandoffPoll = null;
    if (!_updateHandoffActive) return;
    _updateHandoffActive = false;
    lib.endUpdateHandoff();
    _collaboration.endUpdateHandoff();
    final route = _updateHandoffRoute;
    _updateHandoffRoute = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    final pending = List<Map<String, dynamic>>.of(_deferredUpdateIntents);
    _deferredUpdateIntents.clear();
    if (mounted && pending.isNotEmpty) unawaited(_deliverDeferredUpdateIntents(pending));
  }

  Future<void> _deliverDeferredUpdateIntents(List<Map<String, dynamic>> events) async {
    for (final data in events) {
      if (!mounted) return;
      switch (data['event']) {
        case 'androidShare':
          final text = data['text'] as String? ?? '';
          if (text.trim().isNotEmpty) await _handleAndroidShare(text, data['subject'] as String? ?? '');
        case 'androidQuickNote': _openAndroidQuickNote();
        case 'uri':
          final uri = data['uri'] as String?;
          if (uri != null) await _handleFolioUri(uri);
      }
    }
  }

  void _observeUpdateRelease() => _scheduleUpdateNotice();
  Future<void> _openOfficialRelease(OfficialRelease release) async {
    // This Home checker is enabled only on the supported native hosts.
    // Use the existing bridge directly so simulated Android/Windows widget
    // surfaces can exercise the exact canonical URL handoff on Linux CI too.
    try { await Native.call('openUrl', {'url': release.url.toString()}); } catch (_) {}
  }
  late final VoiceAudioBackend _workspaceVoiceBackend =
      widget.voiceCaptureBackend ?? NativeVoiceAudio();
  late final VoiceCaptureController _workspaceVoice;
  String? _voiceFolder, _voiceHoldOwner;
  bool _voiceWidgetOpen = false, _voiceWidgetAllowed = false,
      _voicePersisting = false, _voiceFinishing = false, _voiceForeground = true;
  bool _voiceBackBlocked = false, _voiceErrorScheduled = false;
  int _voiceLifecycleGeneration = 0;
  Timer? _voiceWidgetResumeDeadline;
  String view = 'all', query = '';
  Note? selected;
  final selectedIds = <String>{};
  final selectedTags = <String>{};
  final navHistory = NavigationHistory();
  String? _highlightSectionId;
  bool selectMode = false;
  String? _lastClickedNoteId;
  bool _libraryCollapsed = false;
  bool get _foldersCollapsed => _libraryCollapsed || !lib.showFolders;

  bool get _compactFoldersVisible => !_foldersCollapsed && mobilePage == 0;

  bool _canDockOutline(double width) => width >= (_foldersCollapsed ? 800 : 1000);
  bool _focusMode = false;
  final _activeSection = ValueNotifier<(Note, String)?>(null);

  bool get _canFocusWorkspace =>
      MediaQuery.sizeOf(context).width >= _phoneBreakpoint &&
      view != SystemFolders.attachments &&
      _canInspect(selected);

  bool get _focusActive => _focusMode && _canFocusWorkspace;

  void _toggleFocusMode() {
    if (!_canFocusWorkspace) return;
    setState(() => _focusMode = !_focusMode);
  }

  void _exitFocusModeByEscape() {
    if (_workspaceVoice.phase != VoiceCapturePhase.idle) {
      unawaited(_cancelVoiceHold());
    } else if (editor.currentState?.dismissFocusModeOverlay() != true) {
      _toggleFocusMode();
    }
  }

  // The entered/exited header buttons are different widgets. Native window
  // activation or a removed button can leave focus at the route scope, outside
  // the workspace Shortcuts widget. Handle only otherwise unhandled Escape in
  // the current concentration route; never intercept a modal or another view.
  KeyEventResult _focusEscapeFallback(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (!mounted || !_voiceForeground || !_focusActive ||
        _workspaceFocus.hasFocus ||
        ModalRoute.of(context)?.isCurrent != true ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        keys.isControlPressed || keys.isAltPressed ||
        keys.isShiftPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    _exitFocusModeByEscape();
    return KeyEventResult.handled;
  }
  void _onActiveSectionChanged(Note note, String? blockId) {
    if (!mounted || !identical(selected, note) || !_canInspect(note)) return;
    _activeSection.value = blockId == null ? null : (note, blockId);
  }

  final _foldersScroll = ScrollController();
  final _tagsScroll = ScrollController();

  bool _canInspect(Note? n) => n != null && !n.locked && !n.purged && n.deleted == null;

  void _openSearch({bool all = false}) {
    if (all || view == SystemFolders.attachments) choose(SystemFolders.all);
    setState(() {
      _focusMode = false;
      mobilePage = 1;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) searchFocus.requestFocus();
    });
  }

  Widget _inspector(Note n, {BuildContext? sheet}) {
    final VoidCallback? close = sheet == null
        ? null
        : () => Navigator.of(sheet).pop();
    bool editable() => mounted && selected == n && _canInspect(n);
    return ValueListenableBuilder<(Note, String)?>(
      valueListenable: _activeSection,
      builder: (context, section, _) => FocusInspector(
        key: const ValueKey('focus-inspector'),
        note: n,
        lib: lib,
        globalSearch: !_canInspect(n) || query.trim().isEmpty || !SearchQuery(query).matches(n.plain)
            ? null : SearchQuery(query),
        close: close,
        activeBlockId: identical(section?.$1, n) ? section?.$2 : null,
        jump: (blockId) {
          close?.call();
          if (editable()) editor.currentState?.focusSection(blockId);
        },
        addTag: (raw) {
          if (editable()) editor.currentState?.addTag(raw);
        },
        removeTag: (tag) {
          if (editable()) editor.currentState?.removeTag(tag);
        },
        openBacklink: (location) {
          if (!editable() || location.targetNoteId != n.id) return;
          final source = lib.notes.where((item) => item.id == location.sourceNoteId).firstOrNull;
          // The source may have been protected/removed while the panel was open.
          if (!_canInspect(source)) return;
          close?.call();
          navigateToNote(location.sourceNoteId, backlink: location);
        },
      ),
    );
  }

  Future<void> _showStructure(Note n) async {
    if (!_canInspect(n)) return;
    final width = MediaQuery.sizeOf(context).width - MediaQuery.paddingOf(context).horizontal;
    if (_canDockOutline(width)) {
      await guard(() => lib.preference('showOutline', (!lib.showOutline).toString()));
      return;
    }
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: FractionallySizedBox(heightFactor: .68, child: ListenableBuilder(
          listenable: lib,
          builder: (_, _) => mounted && selected == n && _canInspect(n)
              ? _inspector(n, sheet: sheet) : const SizedBox.shrink(),
        )),
      ),
    );
  }

  Widget _paneChevron({bool right = false, required bool collapsed}) {
    final pointsRight = right != collapsed;
    return Align(
      alignment: right ? Alignment.bottomLeft : Alignment.bottomRight,
      child: Padding(
        padding: EdgeInsets.fromLTRB(right ? 4 : 0, 0, right ? 0 : 4, 4),
        child: IconButton(
          key: ValueKey(right ? 'inspector-toggle' : 'folder-sidebar-toggle'),
          tooltip: right
              ? (collapsed
                    ? lib.t('Show right sidebar', 'Показать правую панель')
                    : lib.t('Hide right sidebar', 'Скрыть правую панель'))
              : (collapsed
                    ? lib.t('Show library', 'Показать библиотеку')
                    : lib.t('Hide library', 'Скрыть библиотеку')),
          onPressed: right ? () => _showStructure(selected!) : toggleSidebar,
          icon: Icon(
            pointsRight
                ? Icons.keyboard_double_arrow_right_rounded
                : Icons.keyboard_double_arrow_left_rounded,
            size: 20,
          ),
        ),
      ),
    );
  }

  /// Keep an existing pane mounted while closed or temporarily hidden by
  /// concentration, but exclude it from layout, hit testing and focus.
  Widget _paneSlot({
    required bool focusActive,
    bool right = false,
    required bool collapsed,
    required Widget child,
  }) => Visibility(
    visible: !focusActive,
    maintainState: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Visibility(visible: !collapsed, maintainState: true, child: child),
        if (collapsed)
          SizedBox(
            width: 40,
            child: _paneChevron(right: right, collapsed: true),
          ),
      ],
    ),
  );

  Widget _workspaceContent({bool showInspector = false, required bool focusing}) {
    if (view == SystemFolders.attachments) {
      return AttachmentsCatalogView(
        lib: lib,
        onOpenSourceNote: (n) {
          choose(SystemFolders.all);
          _selectNoteSingle(n, phone: false);
        },
        onError: error,
      );
    }
    return detail(inspectorVisible: showInspector, concentrating: focusing);
  }

  Widget _foldersColumn() {
    final cs = Theme.of(context).colorScheme;
    return ColoredBox(
      key: const ValueKey('focus-library'),
      color: cs.surfaceContainerLow,
      child: LayoutBuilder(
        builder: (_, box) {
          final footer = box.maxHeight >= 110 ? _globalTags(desktop: true) : null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              Expanded(child: sidebar(includeTags: false)),
              if (footer != null)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (box.maxHeight * .30).clamp(44.0, 176.0),
                  ),
                  child: footer,
                ),
              _paneChevron(collapsed: false),
            ],
          );
        },
      ),
    );
  }

  Widget _wideWorkspace(BoxConstraints box, {required bool focusActive}) {
    final cs = Theme.of(context).colorScheme;
    final canInspect = view != SystemFolders.attachments && _canInspect(selected);
    final showInspector = canInspect && lib.showOutline && _canDockOutline(box.maxWidth);
    final foldersCollapsed = _foldersCollapsed;
    // Keep room for the editor even when panes were stretched on a larger
    // display. Adjust effective (not saved) widths while the window is narrow.
    const minEditor = 350.0;
    const minNotes = 196.0;
    const minFolder = 156.0;
    const minOutline = 168.0;
    final dividerSpace = 7.0 + (foldersCollapsed ? 40 : 7)
        + (showInspector ? 7 : canInspect ? 40 : 0);
    final available = box.maxWidth - dividerSpace;
    final leftAdjustment = ((box.maxWidth - 1050) * .20).clamp(-64.0, 0.0);
    final listAdjustment = ((box.maxWidth - 1050) * .09).clamp(-34.0, 0.0);
    final outlineBudget = showInspector ? minOutline : 0.0;
    final maxFolder = (available - minNotes - minEditor - outlineBudget)
        .clamp(minFolder, 380.0);
    final folderWidth = (lib.sidebarWidth + leftAdjustment).clamp(minFolder, maxFolder);
    final left = foldersCollapsed ? 0.0 : folderWidth;
    final maxNotes = (available - left - minEditor - outlineBudget)
        .clamp(minNotes, 474.0);
    final notesWidth = (272 + lib.listWidth - Library.defaultListWidth + listAdjustment)
        .clamp(minNotes, maxNotes);
    final maxOutline = (available - left - notesWidth - minEditor)
        .clamp(minOutline, 360.0);
    final outlineWidth = lib.outlineWidth.clamp(minOutline, maxOutline);
    return Row(
      children: [
        _paneSlot(
          focusActive: focusActive,
          collapsed: foldersCollapsed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: folderWidth, child: _foldersColumn()),
              SplitDivider(
                key: const ValueKey('sidebar-divider'),
                tooltip: lib.t('Drag to resize folders (double-click to reset)', 'Ширина папок (двойной клик — сброс)'),
                onDelta: (dx) => setState(() {
                  lib.sidebarWidth = (folderWidth + dx - leftAdjustment).clamp(180.0, 380.0);
                }),
                onDragEnd: () => lib.preference('sidebarWidth', lib.sidebarWidth.toStringAsFixed(1)),
                onReset: () => lib.preference('sidebarWidth', Library.defaultSidebarWidth.toString()),
              ),
            ],
          ),
        ),
        Visibility(
          visible: !focusActive,
          maintainState: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                key: const ValueKey('focus-notes-column'),
                width: notesWidth,
                child: noteList(independentColumn: true),
              ),
              SplitDivider(
                key: const ValueKey('list-divider'),
                tooltip: lib.t('Drag to resize notes (double-click to reset)', 'Ширина списка заметок (двойной клик — сброс)'),
                onDelta: (dx) => setState(() {
                  lib.listWidth = (notesWidth + dx - listAdjustment +
                      Library.defaultListWidth - 272).clamp(240.0, 520.0);
                }),
                onDragEnd: () => lib.preference('listWidth', lib.listWidth.toStringAsFixed(1)),
                onReset: () => lib.preference('listWidth', Library.defaultListWidth.toString()),
              ),
            ],
          ),
        ),
        Expanded(
          child: _workspaceContent(showInspector: showInspector, focusing: focusActive),
        ),
        if (canInspect)
          _paneSlot(
            focusActive: focusActive,
            right: true,
            collapsed: !showInspector,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SplitDivider(
                  key: const ValueKey('inspector-divider'),
                  tooltip: lib.t('Drag to resize outline (double-click to reset)', 'Ширина структуры (двойной клик — сброс)'),
                  onDelta: (dx) => setState(() {
                    lib.outlineWidth = (outlineWidth - dx).clamp(minOutline, 360.0);
                  }),
                  onDragEnd: () => lib.preference('outlineWidth', lib.outlineWidth.toStringAsFixed(1)),
                  onReset: () => lib.preference('outlineWidth', Library.defaultOutlineWidth.toString()),
                ),
                SizedBox(
                  width: outlineWidth,
                  child: ColoredBox(
                    color: cs.surfaceContainerLow,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _inspector(selected!)),
                        _paneChevron(right: true, collapsed: false),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _compactWorkspace(BoxConstraints box, {required bool focusActive}) {
    final cs = Theme.of(context).colorScheme;
    final foldersVisible = _compactFoldersVisible;
    final canInspect = view != SystemFolders.attachments && _canInspect(selected);
    final navigatorWidth = (box.maxWidth * .32).clamp(194.0, 265.0);
    return Row(
      children: [
        Visibility(
          visible: !focusActive,
          maintainState: true,
          child: SizedBox(
            width: navigatorWidth,
            child: ColoredBox(
              color: cs.surfaceContainerLow,
              child: Column(
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Visibility(
                          visible: foldersVisible,
                          maintainState: true,
                          child: sidebar(),
                        ),
                        Visibility(
                          visible: !foldersVisible,
                          maintainState: true,
                          child: noteList(),
                        ),
                      ],
                    ),
                  ),
                  _paneChevron(collapsed: !foldersVisible),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: _workspaceContent(focusing: focusActive)),
        if (canInspect && !focusActive)
          SizedBox(width: 40, child: _paneChevron(right: true, collapsed: true)),
      ],
    );
  }


  Widget _searchField({bool launcher = false}) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final openAll = launcher || view == SystemFolders.attachments;
    final hint = lib.t('Search notes', 'Поиск заметок');
    return Padding(
      padding: EdgeInsets.fromLTRB(phone ? 16 : 14, 12, phone ? 16 : 14, 10),
      child: TextField(
        key: ValueKey(launcher ? 'focus-launch-search' : 'focus-search'),
        controller: launcher ? null : search,
        focusNode: launcher ? null : searchFocus,
        readOnly: openAll, showCursor: !openAll,
        onTap: openAll ? () => _openSearch(all: true) : null,
        onChanged: (v) => setState(() => query = v),
        textInputAction: TextInputAction.search,
        style: TextStyle(fontSize: phone ? 16 : 14),
        decoration: InputDecoration(
          hintText: hint, prefixIcon: const Icon(AppIcons.search, size: 21),
          suffixIcon: query.isEmpty || openAll ? null : IconButton(
            tooltip: lib.t('Clear', 'Очистить'),
            onPressed: () { search.clear(); setState(() => query = ''); },
            icon: const Icon(AppIcons.clear, size: 18)),
          filled: true, fillColor: cs.surfaceContainer,
          enabledBorder: OutlineInputBorder(borderRadius: AppRadii.brSm,
            borderSide: BorderSide(color: cs.outlineVariant.withValues(alpha: .55))),
          focusedBorder: OutlineInputBorder(borderRadius: AppRadii.brSm,
            borderSide: BorderSide(color: cs.primary, width: 1.4)),
          contentPadding: EdgeInsets.symmetric(vertical: phone ? 13 : 10),
          isDense: true,
          prefixIconConstraints: BoxConstraints(minWidth: 42, minHeight: phone ? 48 : 40),
        ),
      ),
    );
  }

  int mobilePage = 0;
  bool _quickNoteBanner = false;
  bool isFullscreen = false;
  (Note, bool)? _editorIdentity;
  late final NoteCollaboration _collaboration;
  GlobalKey<NoteEditorState> editor = GlobalKey<NoteEditorState>();

  GlobalKey<NoteEditorState> _keyForEditor(Note n) {
    final identity = (n, lib.unlocked.contains(n.id));
    if (_editorIdentity != identity) {
      _editorIdentity = identity;
      editor = GlobalKey<NoteEditorState>();
    }
    return editor;
  }
  final search = TextEditingController();
  final collapsed = <String>{};
  final sidebarFocus = FocusNode(debugLabel: 'sidebar');
  final listFocus = FocusNode(debugLabel: 'note-list');
  final _workspaceFocus = FocusNode(debugLabel: 'workspace-shortcuts');
  final ValueNotifier<String?> _openSwipeNoteId = ValueNotifier<String?>(null);
  bool _editingFolderHeading = false;
  final TextEditingController _folderHeadingCtrl = TextEditingController();
  late final FocusNode _folderHeadingFocus;
  String? _draggingFolderId;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _releaseChecker = widget.updateChecker ?? (widget.enableReleaseChecks &&
        lib.dataDirectory.isNotEmpty ? ReleaseUpdateChecker(
          currentVersion: kAppVersion, readSetting: lib.db.getSetting,
          writeSetting: lib.db.setting, everyLaunch:true,
        ) : null);
    _automaticUpdater = widget.automaticUpdateController ??
      (widget.enableReleaseChecks && lib.dataDirectory.isNotEmpty ? AutomaticUpdateController(
        backend: NativeAutomaticUpdateBackend(
          currentVersion: kAppVersion,
          databaseSchema: () => lib.schemaVersion,
          readOptIn: () async => await _automaticUpdater?.hasManualConsent() ?? false,
          manualConsentNonce:()=>_automaticUpdater?.manualConsentNonce,
          isForeground: () => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
          beginAndroidHandoff: () => _beginUpdateHandoff(showBarrier: true),
          endAndroidHandoff: _endAndroidUpdateHandoff,
        ),
        readSetting: lib.db.getSetting, writeSetting: lib.db.setting, manualOnly:true,
      ) : null);
    _releaseChecker?.addListener(_observeUpdateRelease);
    if (_automaticUpdater != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_automaticUpdater.start());
      });
    }
    if (_releaseChecker != null) WidgetsBinding.instance.addPostFrameCallback((_) {
      if(!mounted)return;
      _releaseStartupTimer=Timer(widget.releaseStartupDelay,() {
        _releaseStartupTimer=null;
        _releaseDelayElapsed=true;
        _startReleaseDiscoveryWhenReady();
      });
    });
    FocusManager.instance.addLateKeyEventHandler(_focusEscapeFallback);
    _workspaceVoice = VoiceCaptureController(
      backend: _workspaceVoiceBackend,
      isAllowed: () => _voiceAllowed && _voiceFolder != null &&
          (ModalRoute.of(context)?.isCurrent ?? true),
    )..addListener(_voicePhaseChanged);
    _collaboration = NoteCollaboration(
      lib,
      onChanged: _refreshSharedEditor,
      onIssue: _showCollaborationIssue,
    );
    _folderHeadingFocus = FocusNode(debugLabel: 'folder-heading-edit')
      ..addListener(() {
        if (!_folderHeadingFocus.hasFocus && _editingFolderHeading) {
          _commitFolderHeadingRename();
        }
      });
    if (lib.openLastNoteOnStartup) {
      final last = lib.resolveLastOpenedNote();
      if (last != null) {
        selected = last;
        mobilePage = 2;
        lib.ensureNoteAttachmentsLoaded(last);
      }
    }
    if (lib.syncProviderChoicePending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_chooseSyncProvider());
      });
    } else if (lib.hasActiveSyncConfig && lib.activeSyncOnStartup) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) lib.syncSilent();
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
          if (_updateHandoffActive) {
            if (data['event'] == 'androidWidget') return 'widgetUnavailable';
            if (const ['androidShare','androidQuickNote','uri'].contains(data['event'])) {
              _deferredUpdateIntents.add(data);
              return '';
            }
          }
          switch (data['event']) {
            case 'updateCloseAborted':
              _releaseUpdateHandoff();
            case 'closing':
              final token = data['updateCloseToken'];
              final requestUpdate = token is String && (_automaticUpdater?.allowAutomaticInstallOnExit ?? false);
              var allowUpdate = false;
              if (requestUpdate) allowUpdate = await _beginUpdateHandoff(showBarrier: false);
              if (!allowUpdate) {
                await lib.flush();
                if (lib.saveFailed) await lib.retrySaving();
              }
              allowUpdate = allowUpdate && !lib.saveFailed &&
                  (_automaticUpdater?.allowAutomaticInstallOnExit ?? false);
              if (!allowUpdate && _updateHandoffActive) _releaseUpdateHandoff();
              await Native.tryCall('closeReply', {'ready': !lib.saveFailed,
                if (token is String) 'updateCloseToken': token,
                'allowAutomaticUpdate': allowUpdate});
              return lib.saveFailed ? 'failed' : 'ready';
            case 'reload':
              await lib.reloadFromDisk(activeNoteId: selected?.id);
              if (mounted && selected != null) {
                selected = lib.notes
                    .where((n) => n.id == selected!.id && !n.purged)
                    .firstOrNull;
                setState(() {});
              }
            case 'fullscreenChanged':
              if (mounted) {
                setState(() => isFullscreen = data['value'] == true);
              }
            case 'openNote':
              await lib.reloadFromDisk(activeNoteId: selected?.id);
              final targetId = data['noteId'] as String?;
              if (mounted && targetId != null) {
                navigateToNote(targetId);
              }
            case 'uri':
              final rawUri = data['uri'] as String?;
              if (mounted && rawUri != null) {
                await _handleFolioUri(rawUri);
              }
            case 'androidShare':
              final text = (data['text'] as String?) ?? '';
              final subject = (data['subject'] as String?) ?? '';
              if (mounted && text.trim().isNotEmpty) {
                await _handleAndroidShare(text, subject);
              }
            case 'androidWidget':
              if (mounted) return await _handleAndroidWidget(data);
            case 'androidQuickNote':
              if (mounted) {
                _openAndroidQuickNote();
              }
          }
        } catch (_) {}
      }
      return '';
    });
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await Native.tryCall('widgetReady');
        while (mounted) {
          final pending = await Native.consumePendingAndroidIntent();
          if (!mounted || pending == null) return;
          final ev = pending['event'] as String?;
          if (ev == 'androidShare') {
            await _handleAndroidShare(
              (pending['text'] as String?) ?? '',
              (pending['subject'] as String?) ?? '',
            );
          } else if (ev == 'androidWidget') {
            final outcome = await _handleAndroidWidget(pending, cold: true);
            if (outcome != 'widgetApplied' && mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                lib.t('The widget item changed or is unavailable. Try again.',
                    'Пункт изменился или недоступен. Повторите действие.'),
              )));
            }
          } else if (ev == 'androidQuickNote') {
            _openAndroidQuickNote();
          }
        }
      });
    }
  }

  Future<String> _handleAndroidWidget(Map<String, dynamic> data, {bool cold = false}) async {
    switch (data['action']) {
      case 'voice':
        return _requestWidgetVoice();
      case 'new':
        final n = lib.create(SystemFolders.notes);
        navigateToNote(n.id);
        return 'widgetApplied';
      case 'checklists':
        choose(SystemFolders.checklist);
        return 'widgetApplied';
      case 'search':
        _openSearch(all: true);
        return 'widgetApplied';
      case 'open':
        final id = data['noteId'];
        if (id is String && lib.widgetNote(id) != null) {
          navigateToNote(id);
          return 'widgetApplied';
        }
      case 'toggle':
        final id = data['noteId'];
        final block = data['blockId'];
        final expected = data['expected'];
        if (id is! String || block is! String || expected is! bool) break;
        // A live editor owns undo history and checklist reordering. Use its
        // regular callback; otherwise mutate the current repository object.
        final live =
            selected?.id == id && identical(selected, lib.widgetNote(id)) &&
                identical(editor.currentState?.note, selected)
            ? editor.currentState
            : null;
        final applied = lib.toggleWidgetCheck(
          id,
          block,
          expected,
          editorToggle: live == null ? null : live.toggleCheckItem,
        );
        if (applied) {
          await lib.flush();
          if (!lib.saveFailed) {
            if (cold && mounted && lib.widgetNote(id) != null) navigateToNote(id);
            return 'widgetApplied';
          }
        }
    }
    return 'widgetUnavailable';
  }

  void _openAndroidQuickNote({bool forceNew = false}) {
    final qn = lib.openOrCreateQuickNote(forceNew: forceNew);
    lib.markOpened(qn);
    setState(() {
      view = SystemFolders.quickNotes;
      selected = qn;
      mobilePage = 2;
      _quickNoteBanner = true;
    });
  }

  /// Handles shared URLs/text from Android browsers (Auto Link Title style):
  /// creates a new note with site title + description + link, or inserts into
  /// an existing note chosen by the user.
  Future<void> _handleAndroidShare(String sharedText, String subject) async {
    final link = Uri.tryParse(sharedText.trim());
    if (link?.fragment.startsWith('mango-note=') ?? false) {
      await guard(() => _joinSharedNote(initial: sharedText.trim()));
      return;
    }
    final choice = await showShareLinkSheet(
      context: context,
      lib: lib,
      sharedText: sharedText,
      sharedSubject: subject,
    );
    if (choice == null || !mounted) return;
    final cleanUrl = choice.url.trim();
    final titleText = choice.title.trim();
    final descText = choice.description.trim();

    if (choice.targetExistingNote != null) {
      final target = choice.targetExistingNote!;
      await lib.ensureNoteAttachmentsLoaded(target);
      if (cleanUrl.isNotEmpty) {
        final label = titleText.isNotEmpty ? titleText : cleanUrl;
        target.blocks.add({
          'id':uid(),'type':'text','text':label,
          'marks':[{'a':0,'b':label.length,'s':LinkUtils.encodeExternal(cleanUrl)}],
        });
        if(descText.isNotEmpty) {
          target.blocks.add({'id':uid(),'type':'text','text':descText,'marks':<dynamic>[]});
        }
      } else if (descText.isNotEmpty) {
        target.blocks.add({
          'id': uid(),
          'type': 'text',
          'text': descText,
          'marks': <dynamic>[],
        });
      }
      lib.changed(target);
      _selectNoteSingle(
        target,
        phone: MediaQuery.sizeOf(context).width < _phoneBreakpoint,
      );
      return;
    }

    // Create a brand new note: Title = site title, body = description + link.
    final created = lib.create(SystemFolders.notes);
    created.title = titleText.isNotEmpty
        ? titleText
        : (cleanUrl.isNotEmpty ? LinkUtils.hostOf(cleanUrl) : '');
    created.blocks = [];
    if (descText.isNotEmpty) {
      created.blocks.add({
        'id': uid(),
        'type': 'text',
        'text': descText,
        'marks': <dynamic>[],
      });
    }
    if (cleanUrl.isNotEmpty) {
      final label=created.title.isNotEmpty?created.title:cleanUrl;
      created.blocks.add({
        'id':uid(),'type':'text','text':label,
        'marks':[{'a':0,'b':label.length,'s':LinkUtils.encodeExternal(cleanUrl)}],
      });
    }
    if (created.blocks.isEmpty) {
      created.blocks.add({
        'id': uid(),
        'type': 'text',
        'text': choice.rawText,
        'marks': <dynamic>[],
      });
    }
    lib.changed(created);
    setState(() {
      view = SystemFolders.all;
      selected = created;
      mobilePage = 2;
    });
  }

  Future<void> _showFolderBottomSheet(Folder folder) async {
    final cs = Theme.of(context).colorScheme;
    final action = await AppMotion.showStackedSheet<String>(
      context: context,
      maxHeightFactor: 0.78,
      builder: (ctx) => SingleChildScrollView(
        physics: AppMotion.scrollPhysics(ctx, alwaysScrollable: false),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, PanelSpacing.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Icon(
                    folder.rule != null
                        ? AppIcons.smartFolder
                        : AppIcons.folder,
                    color: cs.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: PanelSpacing.tight),
            ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
              key: const ValueKey('folder-sheet-rename'),
              shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
              leading: const Icon(AppIcons.rename),
              title: Text(lib.t('Rename', 'Переименовать')),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            if (folder.rule != null)
              ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
                shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
                leading: const Icon(AppIcons.smartFolder),
                title: Text(
                  lib.t('Edit Smart Folder…', 'Настроить критерии…'),
                ),
                onTap: () => Navigator.pop(ctx, 'edit_smart'),
              ),
            if (folder.rule == null) ...[
              ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
                shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
                leading: const Icon(AppIcons.newFolder),
                title: Text(lib.t('Add subfolder', 'Добавить подпапку')),
                onTap: () => Navigator.pop(ctx, 'nested'),
              ),
              ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
                shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
                leading: const Icon(AppIcons.smartFolder),
                title: Text(
                  lib.t(
                    'Convert to Smart Folder…',
                    'Преобразовать в умную папку…',
                  ),
                ),
                onTap: () => Navigator.pop(ctx, 'convert_smart'),
              ),
            ],
            if (folder.parent != null && folder.rule == null)
              ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
                shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
                leading: const Icon(Icons.drive_file_move_rtl_rounded),
                title: Text(
                  lib.t('Move to top level', 'На верхний уровень'),
                ),
                onTap: () => Navigator.pop(ctx, 'move_root'),
              ),
            const Divider(height: 1),
            ListTile(
                minTileHeight: PanelSpacing.target(ctx),
                minVerticalPadding: PanelSpacing.tight,
              key: const ValueKey('folder-sheet-delete'),
              shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
              leading: Icon(AppIcons.trash, color: cs.error),
              title: Text(
                lib.t('Remove folder', 'Удалить папку'),
                style: TextStyle(color: cs.error),
              ),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action != null && mounted) {
      await guard(() => folderAction(action, folder));
    }
  }

  Future<void> _handleFolioUri(String rawUri) async {
    final parsed = LinkUtils.parseFolioUri(rawUri);
    if (parsed == null) return;
    if (parsed.action == 'note' && parsed.noteId != null) {
      navigateToNote(parsed.noteId!, sectionBlockId: parsed.sectionBlockId);
    } else if (parsed.action == 'quick-note') {
      await Native.openQuickNote(uri: rawUri);
    }
  }

  /// Navigates to [noteId] (optionally focusing [sectionBlockId]) and pushes onto Back/Forward history.
  void navigateToNote(
    String noteId, {
    String? sectionBlockId,
    BacklinkLocation? backlink,
    bool recordHistory = true,
  }) {
    final target = lib.notes
        .where((n) => n.id == noteId && !n.purged && n.deleted == null)
        .firstOrNull;
    if (target == null || (backlink != null &&
        (!_canInspect(target) || backlink.sourceNoteId != target.id))) return;
    lib.markOpened(target);
    lib.ensureNoteAttachmentsLoaded(target);
    if (recordHistory) {
      navHistory.visit(target.id, sectionBlockId: sectionBlockId, backlink: backlink);
    }
    setState(() {
      selectedIds.clear();
      selectMode = false;
      selected = target;
      _highlightSectionId = sectionBlockId;
      _lastClickedNoteId = target.id;
      mobilePage = 2;
    });
    if (backlink != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(selected, target) && _canInspect(target)) {
          final state = editor.currentState;
          if (state != null && !state.focusBacklink(backlink)) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(lib.t('The mention has changed. Opened its source note.',
                  'Упоминание изменилось. Открыта заметка-источник.')),
            ));
          }
        }
      });
    } else if (sectionBlockId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(selected, target)) editor.currentState?.focusSection(sectionBlockId);
      });
    }
  }

  bool get _canReturnFromBacklink => navHistory.canGoBack &&
      navHistory.current?.backlink != null && navHistory.current?.noteId == selected?.id;

  bool _returnFromBacklink() {
    if (!_canReturnFromBacklink) return false;
    final before = selected;
    navBack();
    return selected != before;
  }

  void navBack() {
    final prev = navHistory.back();
    if (prev != null) {
      navigateToNote(
        prev.noteId,
        sectionBlockId: prev.sectionBlockId,
        backlink: prev.backlink,
        recordHistory: false,
      );
    }
  }

  void navForward() {
    final next = navHistory.forward();
    if (next != null) {
      navigateToNote(
        next.noteId,
        sectionBlockId: next.sectionBlockId,
        backlink: next.backlink,
        recordHistory: false,
      );
    }
  }

  void toggleSidebar() {
    if (_focusActive) return;
    final width = MediaQuery.sizeOf(context).width;
    if (width < _phoneBreakpoint) {
      setState(() {
        mobilePage = mobilePage == 0 ? 1 : 0;
      });
      return;
    }
    final collapse = width < _wideBreakpoint ? _compactFoldersVisible : !_foldersCollapsed;
    setState(() {
      _libraryCollapsed = collapse;
      if (width < _wideBreakpoint) mobilePage = collapse ? 1 : 0;
    });
    if (!collapse && !lib.showFolders) {
      guard(() => lib.preference('showFolders', 'true'));
    }
  }

  Future<void> _toggleFolderSection() async {
    final show = _foldersCollapsed;
    setState(() {
      _libraryCollapsed = false;
      mobilePage = show ? 0 : 1;
    });
    await guard(() => lib.preference('showFolders', show.toString()));
  }

  Future<void> toggleFullscreen() async {
    final next = await Native.toggleFullscreen();
    if (mounted) setState(() => isFullscreen = next);
  }

  Future<void> openInNewWindow(Note n) async {
    await guard(() async {
      await lib.flush();
      await Native.openNoteWindow(
        n.id,
        title: n.locked
            ? lib.t('Protected note', 'Защищённая заметка')
            : n.title.trim().isEmpty
            ? lib.t('New Note', 'Новая заметка')
            : n.title.trim(),
      );
    });
  }

  void duplicateNote(Note n) {
    try {
      final copy = lib.duplicateNote(n);
      setState(() => selected = copy);
    } catch (e) {
      error(e);
    }
  }

  void clearMultiSelection() {
    if (selectedIds.isNotEmpty || selectMode) {
      setState(() {
        selectedIds.clear();
        selectMode = false;
      });
    }
  }

  List<Note> get _multiSelectedNotes => lib.notes
      .where((n) => selectedIds.contains(n.id) && !n.purged)
      .toList();

  void _selectNoteSingle(Note n, {required bool phone}) {
    _openSwipeNoteId.value = null;
    navHistory.visit(n.id);
    setState(() {
      selectedIds.clear();
      selectMode = false;
      selected = n;
      _highlightSectionId = null;
      _lastClickedNoteId = n.id;
      mobilePage = 2;
    });
    lib.markOpened(n);
    lib.ensureNoteAttachmentsLoaded(n);
  }

  void _handleNoteTap(Note n, List<Note> currentList, {required bool phone}) {
    if (!phone) listFocus.requestFocus();
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift && _lastClickedNoteId != null) {
      final start = currentList.indexWhere((x) => x.id == _lastClickedNoteId);
      final end = currentList.indexWhere((x) => x.id == n.id);
      if (start >= 0 && end >= 0) {
        final lo = start < end ? start : end;
        final hi = start < end ? end : start;
        setState(() {
          for (int i = lo; i <= hi; i++) {
            selectedIds.add(currentList[i].id);
          }
          selected = n;
        });
        lib.ensureNoteAttachmentsLoaded(n);
        return;
      }
    }
    if (ctrl || selectMode) {
      setState(() {
        if (!selectedIds.add(n.id)) {
          selectedIds.remove(n.id);
        }
        _lastClickedNoteId = n.id;
        selected = n;
      });
      lib.ensureNoteAttachmentsLoaded(n);
      return;
    }
    if (!phone && view == SystemFolders.attachments) choose(SystemFolders.all);
    _selectNoteSingle(n, phone: phone);
  }

  void _toggleNoteMultiSelection(Note n) {
    _openSwipeNoteId.value = null;
    setState(() {
      selectMode = true;
      if (!selectedIds.add(n.id)) selectedIds.remove(n.id);
      _lastClickedNoteId = n.id;
    });
  }

  String folderDisplayName(String folderId) => switch (folderId) {
    SystemFolders.notes => lib.t('All Notes', 'Все заметки'),
    SystemFolders.quickNotes => lib.t('Quick Notes', 'Быстрые заметки'),
    SystemFolders.imported => lib.t('Imported Notes', 'Импортированные заметки'),
    SystemFolders.callRecordings =>
      lib.t('Call Recordings', 'Записи разговоров'),
    _ =>
      lib.folders
              .where((f) => f.id == folderId && !f.removed)
              .firstOrNull
              ?.name ??
          lib.t('All Notes', 'Все заметки'),
  };

  Future<void> toggleProtection(Note n) async {
    await guard(() async {
      if (_collaboration.linkFor(n) != null) {
        throw StateError(lib.t(
          'End collaboration before protecting this note.',
          'Завершите совместную работу, прежде чем защищать заметку.',
        ));
      }
      if (n.locked) {
        await lib.lockAll();
        setState(() {});
      } else {
        if (await confirm(
          lib.t('Protect this note?', 'Защитить заметку?'),
          lib.t(
            'Device authentication protects encrypted text, drawings and attachments. Protected notes are excluded from future sync. Previously uploaded copies may remain in cloud history.',
            'Проверка устройства защищает зашифрованные текст, рисунки и вложения. Защищённые заметки исключаются из дальнейшего обмена. Ранее выгруженные копии могут остаться в истории облака.',
          ),
        )) {
          await lib.protect(n);
        }
      }
    });
  }

  void cyclePaneFocus() {
    if (sidebarFocus.hasFocus) {
      listFocus.requestFocus();
    } else if (listFocus.hasFocus) {
      if (selected != null) {
        editor.currentState?.focusFirstBlock();
      } else if (!_foldersCollapsed) {
        sidebarFocus.requestFocus();
      }
    } else if (!_foldersCollapsed) {
      sidebarFocus.requestFocus();
    } else {
      listFocus.requestFocus();
    }
  }

  void selectAdjacentNote(int delta) {
    final visible = lib.listVisible(view, query, selectedTags:selectedTags.isEmpty?null:selectedTags);
    if (visible.isEmpty) return;
    final idx =
        selected == null ? -1 : visible.indexWhere((n) => n.id == selected!.id);
    final nextIdx = idx < 0
        ? (delta > 0 ? 0 : visible.length - 1)
        : (idx + delta).clamp(0, visible.length - 1);
    final next = visible[nextIdx];
    lib.markOpened(next);
    lib.ensureNoteAttachmentsLoaded(next);
    setState(() {
      selected = next;
      _lastClickedNoteId = next.id;
    });
  }

  Future<void> renameCurrentTarget() async {
    if (sidebarFocus.hasFocus) {
      final f = lib.folders
          .where((x) => x.id == view && x.id != 'notes' && !x.removed)
          .firstOrNull;
      if (f != null) {
        await folderAction('rename', f);
        return;
      }
    }
    if (selected != null && !selected!.locked && selected!.deleted == null) {
      editor.currentState?.focusTitle();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _voiceForeground = true;
      _startReleaseDiscoveryWhenReady();
      if (_updateHandoffActive) unawaited(_pollUpdateHandoff());
      else _deliverWidgetVoiceOnResume();
    }
    if (state == AppLifecycleState.detached) _clearPendingWidgetVoice();
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _voiceForeground = false;
      _voiceLifecycleGeneration++;
      _voiceWidgetAllowed = false;
      if (_workspaceVoice.phase != VoiceCapturePhase.idle) unawaited(_cancelVoiceHold());
    }
    if (state == AppLifecycleState.resumed && lib.dataDirectory.isNotEmpty) {
      _collaboration.poll();
    }
    if (!Native.busy &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      lib.lockAll().then((_) {
        if (mounted) setState(() {});
      });
    } else if (state == AppLifecycleState.resumed &&
        lib.hasActiveSyncConfig &&
        lib.activeSyncOnStartup) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (lib.lastSyncedAt == null || now - lib.lastSyncedAt! > 15000) {
        lib.syncSilent();
      }
    }
  }

  void error(Object e) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> guard(Future<void> Function() task) async {
    try {
      await task();
    } catch (e) {
      error(e);
    }
  }

  Folder? get _editableCurrentFolder => lib.folders
      .where((f) => f.id == view && f.id != SystemFolders.notes && !f.removed)
      .firstOrNull;

  void _startEditingFolderHeading() {
    final folder = _editableCurrentFolder;
    if (folder == null) return;
    setState(() {
      _editingFolderHeading = true;
      _folderHeadingCtrl.text = folder.name;
      _folderHeadingCtrl.selection = TextSelection(
        baseOffset: 0,
        extentOffset: folder.name.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editingFolderHeading) {
        _folderHeadingFocus.requestFocus();
      }
    });
  }

  Future<void> _commitFolderHeadingRename({bool cancel = false}) async {
    if (!_editingFolderHeading) return;
    final folder = _editableCurrentFolder;
    final nextName = _folderHeadingCtrl.text.trim();
    setState(() => _editingFolderHeading = false);
    if (!cancel && folder != null && nextName.isNotEmpty && nextName != folder.name) {
      folder.name = nextName;
      await lib.folderSave(folder);
    }
  }

  void choose(String id) {
    _openSwipeNoteId.value = null;
    _editingFolderHeading = false;
    setState(() {
      view = id;
      selectedTags.clear();
      selected = null;
      selectedIds.clear();
      selectMode = false;
      query = '';
      search.clear();
      mobilePage = 1;
    });
  }

  final _pendingTagReplacements = <String>{};

  String get _tagFilterView => switch (selectedTags.length) {
    0 => SystemFolders.all,
    1 => selectedTags.first,
    _ => 'tags',
  };

  void _pruneUnusedTagFilters() {
    if (selectedTags.isEmpty && view != 'tags' && !view.startsWith('#')) {
      return;
    }
    final usedTags = lib.tags().toSet();
    selectedTags.removeWhere(
      (tag) => !usedTags.contains(tag) && !_pendingTagReplacements.contains(tag),
    );
    // Reconcile the filter without closing the note being edited.
    view = _tagFilterView;
  }

  Future<void> _replaceTag(String oldTag, String newTag) async {
    _pendingTagReplacements.add(oldTag);
    try {
      final open = selected;
      final touched = await lib.renameTag(oldTag, newTag);
      if (mounted && open != null && touched > 0) {
        editor.currentState?.syncAfterTagEdit(open);
      }
      if (mounted && selectedTags.remove(oldTag)) selectedTags.add(newTag);
    } finally {
      _pendingTagReplacements.remove(oldTag);
      if (mounted) setState(_pruneUnusedTagFilters);
    }
  }

  void toggleTagFilter(String tag) {
    final norm = TagUtils.normalize(tag);
    if (norm.isEmpty) return;
    setState(() {
      if (!selectedTags.add(norm)) {
        selectedTags.remove(norm);
      }
      selected = null;
      selectedIds.clear();
      selectMode = false;
      view = _tagFilterView;
      mobilePage = 1;
    });
  }

  Future<void> _chooseTagColor() async {
    final tag = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(lib.t('Choose a tag', 'Выбрать тег')),
        children: [
          for (final tag in lib.tags())
            SimpleDialogOption(
              key: ValueKey('choose-tag-color-$tag'),
              onPressed: () => Navigator.pop(ctx, tag),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TagPill(tag: tag),
              ),
            ),
        ],
      ),
    );
    if (mounted && tag != null) {
      await showTagColorPicker(context, lib, tag);
    }
  }

  Future<void> _showTagMenu(String tag, Offset position) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: [
        PopupMenuItem(
          height: PanelSpacing.target(context),
          value: 'color',
          child: Text(tagColorAction(lib)),
        ),
        PopupMenuItem(
          height: PanelSpacing.target(context),
          value: 'rename',
          child: Text(lib.t('Rename tag…', 'Переименовать тег…')),
        ),
        PopupMenuItem(
          height: PanelSpacing.target(context),
          value: 'merge',
          child: Text(lib.t('Merge with tag…', 'Объединить с тегом…')),
        ),
        PopupMenuItem(
          height: PanelSpacing.target(context),
          value: 'plain',
          child: Text(
            lib.t('Convert to plain text', 'Преобразовать в обычный текст'),
          ),
        ),
        PopupMenuItem(
          height: PanelSpacing.target(context),
          value: 'delete',
          child: Text(
            lib.t('Delete tag from all notes', 'Удалить тег из всех заметок'),
            style: const TextStyle(color: Colors.red),
          ),
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'color':
        await showTagColorPicker(context, lib, tag);
      case 'rename':
        final raw = await askText(
          lib.t('Rename tag', 'Переименовать тег'),
          lib.t('New tag name', 'Новое имя тега'),
          value: tag.startsWith('#') ? tag.substring(1) : tag,
        );
        if (raw == null) return;
        final next = TagUtils.normalize(raw);
        if (next.isEmpty || next == tag) return;
        await _replaceTag(tag, next);
      case 'merge':
        final otherTags = lib.tags().where((t) => t != tag).toList();
        String? target;
        if (otherTags.isNotEmpty) {
          target = await showDialog<String>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: Text(
                lib.t(
                  'Merge $tag into…',
                  'Объединить $tag с…',
                ),
              ),
              children: [
                for (final t in otherTags)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx, t),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: TagPill(tag: t),
                    ),
                  ),
              ],
            ),
          );
        } else {
          final raw = await askText(
            lib.t('Merge tag into', 'Объединить тег с'),
            '#tag',
          );
          if (raw != null) target = TagUtils.normalize(raw);
        }
        if (target == null || target.isEmpty || target == tag) return;
        await _replaceTag(tag, target);
      case 'plain':
        if (await confirm(
          lib.t('Convert tag to plain text?', 'Преобразовать тег в текст?'),
          lib.t(
            'All occurrences of $tag will become regular text without #.',
            'Все упоминания $tag станут обычным текстом без символа #.',
          ),
        )) {
          final open = selected;
          final touched = await lib.convertTagToPlainText(tag);
          if (mounted) {
            if (open != null && touched > 0) {
              editor.currentState?.syncAfterTagEdit(open);
            }
            setState(() {
              selectedTags.remove(tag);
              if (view == tag) view = SystemFolders.all;
            });
          }
        }
      case 'delete':
        if (await confirm(
          lib.t('Delete tag $tag?', 'Удалить тег $tag?'),
          lib.t(
            'This removes $tag from every note. Notes themselves are kept.',
            'Тег $tag будет удалён из всех заметок. Сами заметки сохранятся.',
          ),
        )) {
          final open = selected;
          final touched = await lib.deleteTag(tag);
          if (mounted) {
            if (open != null && touched > 0) {
              editor.currentState?.syncAfterTagEdit(open);
            }
            setState(() {
              selectedTags.remove(tag);
              if (view == tag) view = SystemFolders.all;
            });
          }
        }
    }
  }

  Future<void> _bulkDeleteSelectedTags() async {
    if (selectedTags.isEmpty) return;
    final list = selectedTags.toList()..sort();
    if (!await confirm(
      lib.t(
        'Delete ${list.length} selected tags?',
        'Удалить выбранные теги (${list.length})?',
      ),
      lib.t(
        'Selected tags (${list.join(', ')}) will be removed from all notes.',
        'Выбранные теги (${list.join(', ')}) будут удалены из всех заметок.',
      ),
    )) {
      return;
    }
    final open = selected;
    final touched = await lib.deleteTags(list);
    if (mounted) {
      if (open != null && touched > 0) {
        editor.currentState?.syncAfterTagEdit(open);
      }
      setState(() {
        selectedTags.clear();
        view = SystemFolders.all;
      });
    }
  }

  bool get _voiceSafeContext => mounted &&
      selected?.locked != true && !lib.saveFailed;
  bool get _voiceAllowed => _voiceSafeContext && _voiceForeground;
  bool get _voiceActionAvailable => _voiceSafeContext && _workspaceVoiceBackend.supported &&
      (ModalRoute.of(context)?.isCurrent ?? true) && !_voiceWidgetOpen && !_voicePersisting && !_voiceFinishing &&
      _workspaceVoice.phase == VoiceCapturePhase.idle;
  bool get _voiceAvailable => _voiceActionAvailable && _voiceForeground;

  void _clearPendingWidgetVoice() {
    _voiceWidgetResumeDeadline?.cancel();
    _voiceWidgetResumeDeadline = null;
  }

  String _requestWidgetVoice() {
    // Android may deliver the trusted one-use widget intent before Flutter
    // receives resumed on a warm task. Never drop that event solely because
    // its foreground transition is still in flight; never start the mic here.
    if (!_voiceActionAvailable) return 'widgetUnavailable';
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle == AppLifecycleState.resumed && _voiceAvailable) {
      _clearPendingWidgetVoice();
      unawaited(_openWidgetVoice());
      return 'widgetApplied';
    }
    if (lifecycle == AppLifecycleState.detached) return 'widgetUnavailable';
    // One bounded pending confirmation, not a durable command. Repeated taps
    // coalesce without extending its deadline. Every guard is checked again
    // after foreground return so protected notes/modals/recording stay private.
    _voiceWidgetResumeDeadline ??= Timer(
      const Duration(seconds: 5), _clearPendingWidgetVoice,
    );
    return 'widgetApplied';
  }

  void _deliverWidgetVoiceOnResume() {
    final pending = _voiceWidgetResumeDeadline;
    if (pending == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_voiceWidgetResumeDeadline, pending)) return;
      _clearPendingWidgetVoice();
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          _voiceAvailable) unawaited(_openWidgetVoice());
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  String _voiceDestination() {
    if (SystemFolders.writableSystemFolders.contains(view)) return view;
    return lib.folders.any((f) => f.id == view && !f.removed && f.rule == null)
        ? view : SystemFolders.notes;
  }

  void _beginVoiceHold(String owner) {
    if (!_voiceAvailable) return;
    _voiceFolder = _voiceDestination();
    _voiceHoldOwner = owner;
    AppMotion.hapticImpact();
    unawaited(_workspaceVoice.start());
  }

  void _moveVoiceHold(String owner, LongPressMoveUpdateDetails details) {
    if (_voiceHoldOwner != owner || _workspaceVoice.isLocked ||
        (_workspaceVoice.phase != VoiceCapturePhase.starting &&
         _workspaceVoice.phase != VoiceCapturePhase.recording)) return;
    final offset = details.offsetFromOrigin;
    if (offset.dx <= -72 && offset.dx.abs() > offset.dy.abs()) {
      AppMotion.hapticSelection();
      unawaited(_cancelVoiceHold());
    } else if (offset.dy <= -72 && offset.dy.abs() >= offset.dx.abs()) {
      _workspaceVoice.lock();
      AppMotion.hapticSelection();
    }
  }

  bool get _voiceStopOnTap => _workspaceVoice.isLocked ||
      _workspaceVoice.phase == VoiceCapturePhase.ready;

  void _voiceButtonTap() {
    if (_voiceStopOnTap) {
      unawaited(_finishVoiceHold());
    } else if (_workspaceVoice.phase == VoiceCapturePhase.idle) {
      newNote();
    }
  }

  void _voicePhaseChanged() {
    if (!mounted) return;
    final blocked = _workspaceVoice.phase != VoiceCapturePhase.idle;
    // Rebuild PopScope only on phase entry/exit, not on audio-meter samples.
    if (_voiceBackBlocked != blocked) setState(() => _voiceBackBlocked = blocked);
    if (_workspaceVoice.phase == VoiceCapturePhase.error && !_voiceErrorScheduled) {
      _voiceErrorScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _voiceErrorScheduled = false;
        if (!mounted || _workspaceVoice.phase != VoiceCapturePhase.error) return;
        final message = switch (_workspaceVoice.error) {
          'permission' => lib.t('Microphone access was not granted.', 'Доступ к микрофону не предоставлен.'),
          'start' => lib.t('Could not start recording.', 'Не удалось начать запись.'),
          'interrupted' => lib.t('The recording was interrupted.', 'Запись была прервана.'),
          'save' => lib.t('Could not save this recording.', 'Не удалось сохранить запись.'),
          _ => lib.t('No recording was saved.', 'Запись не сохранена.'),
        };
        if (_voiceForeground) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
        unawaited(_cancelVoiceHold());
      });
    }
  }

  void _endVoiceHold(String owner) {
    if (_voiceHoldOwner != owner) return;
    _voiceHoldOwner = null;
    if (!_workspaceVoice.isLocked) unawaited(_finishVoiceHold());
  }

  void _cancelVoicePointer(String owner) {
    if (_voiceHoldOwner == owner) unawaited(_cancelVoiceHold());
  }

  Future<void> _cancelVoiceHold() async {
    _voiceHoldOwner = null;
    _voiceFolder = null;
    await _workspaceVoice.cancel();
  }

  Future<void> _finishVoiceHold() async {
    if (_voiceFinishing || _voiceFolder == null) return;
    _voiceFinishing = true;
    final folder = _voiceFolder!;
    try {
      final clip = await _workspaceVoice.finish();
      if (clip != null && _voiceAllowed && _voiceFolder == folder) {
        await _saveVoiceClip(folder, clip);
      }
    } finally {
      _voiceFinishing = false;
      if (_workspaceVoice.phase == VoiceCapturePhase.idle) _voiceFolder = null;
    }
  }

  Future<void> _saveVoiceClip(String folder, VoiceClip clip) async {
    if (!_voiceAllowed || _voicePersisting) return;
    setState(() => _voicePersisting = true);
    try {
      final created = await lib.createVoiceNote(folder, clip.data, clip.durationMs);
      if (!mounted) return;
      if (created == null) {
        error(lib.t('No voice note was saved.', 'Голосовая заметка не сохранена.'));
        return;
      }
      if (_voiceForeground && selected?.locked != true) {
        choose(created.folder);
        navigateToNote(created.id);
        await _recognizeNewVoiceNote(created, clip);
      }
    } catch (_) {
      if (mounted) error(lib.t('Could not save this recording.', 'Не удалось сохранить запись.'));
    } finally {
      if (mounted) setState(() => _voicePersisting = false);
    }
  }

  Future<void> _recognizeNewVoiceNote(Note note, VoiceClip clip) async {
    final recognize = openAutomaticTranscription;
    if (recognize == null) return;
    final audio = note.blocks.where((b) => b['type'] == 'file' &&
        b['voiceCapture'] == true).firstOrNull;
    if (audio == null) return;
    final id = audio['id'] as String;
    final lifecycle = _voiceLifecycleGeneration;
    bool allowed() => _voiceAllowed && lifecycle == _voiceLifecycleGeneration &&
        identical(selected, note) &&
        identical(lib.widgetNote(note.id), note) &&
        note.blocks.any((b) => identical(b, audio)) && audio['voiceTranscriptBlockId'] == null;
    // Persisted audio already exists before recognition opens; a denied or
    // unavailable model never causes the original recording to be lost.
    await WidgetsBinding.instance.endOfFrame;
    if (!allowed()) return;
    String? transcript;
    try {
      transcript = await recognize(context,
        () async => allowed() ? clip.data : '', allowed, lib.t);
      if (transcript != null && transcript.trim().isNotEmpty && allowed() &&
          lib.insertVoiceTranscript(note, id, transcript)) {
        await lib.flush();
        return;
      }
    } catch (_) {
      // Keep the already committed voice note and offer the existing retry.
    }
    if (allowed()) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lib.t(
        'Recording saved. You can retry transcription from the audio menu.',
        'Запись сохранена. Расшифровку можно повторить через меню аудио.',
      ))));
    }
  }

  Future<void> _openWidgetVoice() async {
    if (!_voiceAvailable) return;
    _voiceWidgetOpen = _voiceWidgetAllowed = true;
    // Opening the widget never starts the microphone in a background activity.
    // The existing compact recorder requires a visible, explicit Start action.
    try {
      final clip = await showDialog<VoiceClip>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VoiceRecorderDialog(
          backend: _workspaceVoiceBackend,
          translate: lib.t,
          isAllowed: () => _voiceAllowed && _voiceWidgetOpen && _voiceWidgetAllowed,
        ),
      );
      if (clip != null && _voiceAllowed && _voiceWidgetOpen && _voiceWidgetAllowed) {
        await _saveVoiceClip(SystemFolders.notes, clip);
      }
    } finally {
      _voiceWidgetOpen = _voiceWidgetAllowed = false;
    }
  }

  Widget _voiceComposeGesture(String owner, Widget child) {
    if (!_workspaceVoiceBackend.supported) return child;
    // The usual FAB/Tooltip long-press recognizer would win the gesture
    // arena over hold-to-record. Keep hover help and accessibility without
    // registering a second competing long-press recognizer.
    return ListenableBuilder(
      listenable: _workspaceVoice,
      child: child,
      builder: (context, child) {
        final canTap = _voiceStopOnTap ||
            _workspaceVoice.phase == VoiceCapturePhase.idle;
        final label = _voiceStopOnTap
            ? lib.t('Stop and save', 'Стоп и сохранить')
            : _workspaceVoice.phase == VoiceCapturePhase.idle
                ? lib.t('New note', 'Новая заметка')
                : lib.t('Recording', 'Запись');
        // A manual Tooltip provides hover help but its tooltip field alone
        // does not expose a native accessibility label. Publish one actionable
        // button node; leave the physical FAB and long-press gesture unchanged.
        return Semantics(
          container: true,
          excludeSemantics: true,
          button: true,
          enabled: canTap,
          label: label,
          onTap: canTap ? _voiceButtonTap : null,
          child: Tooltip(
            message: label,
            excludeFromSemantics: true,
            triggerMode: TooltipTriggerMode.manual,
            child: Listener(
              onPointerCancel: (_) => _cancelVoicePointer(owner),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPressStart: (_) => _beginVoiceHold(owner),
                onLongPressMoveUpdate: (details) => _moveVoiceHold(owner, details),
                onLongPressEnd: (_) => _endVoiceHold(owner),
                onLongPressCancel: () => _cancelVoicePointer(owner),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _voiceComposeGlyph(BuildContext context, double size, {Color? color}) =>
      ListenableBuilder(
        listenable: _workspaceVoice,
        builder: (context, _) {
          final active = _workspaceVoice.phase != VoiceCapturePhase.idle;
          return AnimatedSwitcher(
            duration: AppMotion.duration(context, AppMotion.normal),
            switchInCurve: AppMotion.enterCurve,
            switchOutCurve: AppMotion.exitCurve,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(scale: animation, child: child),
            ),
            child: _voiceStopOnTap
                ? Icon(Icons.stop_rounded, key: const ValueKey('voice-compose-stop'), size: size, color: color)
                : active
                ? Icon(Icons.mic, key: const ValueKey('voice-compose-mic'), size: size, color: color)
                : FolioIcon(FolioGlyph.compose, key: const ValueKey('voice-compose-glyph'), size: size, color: color),
          );
        },
      );

  Widget _voiceCaptureOverlay(bool phone) => ListenableBuilder(
    listenable: _workspaceVoice,
    builder: (context, _) {
      if (_workspaceVoice.phase == VoiceCapturePhase.idle) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          // On phones, keep the genuine signal immediately to the left of
          // the existing FAB. The FAB remains above the scrim and owns the hold.
          padding: EdgeInsets.fromLTRB(12, 0, phone ? 88 : 12, phone ? 20 : 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 350),
            child: VoiceCapturePanel(
              controller: _workspaceVoice,
              translate: lib.t,
              onCancel: () => unawaited(_cancelVoiceHold()),
              onStop: () => unawaited(_finishVoiceHold()),
            ),
          ),
        ),
      );
    },
  );

  void newNote() {
    if (_workspaceVoice.phase != VoiceCapturePhase.idle ||
        _voiceWidgetOpen || _voicePersisting || _voiceFinishing) return;
    setState(() {
      selectedIds.clear();
      selectMode = false;
      final activeSmartFolder = lib.folders
          .where((f) => f.id == view && !f.removed && f.rule != null)
          .firstOrNull;
      final String targetFolder;
      if (SystemFolders.writableSystemFolders.contains(view)) {
        targetFolder = view;
      } else if (activeSmartFolder != null) {
        final rule = SmartFolderRule.parse(activeSmartFolder.rule);
        final folderCond = rule.conditions
            .where(
              (c) =>
                  !c.negate &&
                  c.type == SmartConditionType.folder &&
                  c.value != null &&
                  c.value != SystemFolders.all,
            )
            .firstOrNull;
        targetFolder = folderCond?.value ?? SystemFolders.notes;
      } else {
        final folder = lib.folders
            .where((f) => f.id == view && !f.removed && f.rule == null)
            .firstOrNull;
        targetFolder = folder?.id ?? SystemFolders.notes;
      }
      final created = lib.create(targetFolder);
      if (activeSmartFolder != null) {
        final rule = SmartFolderRule.parse(activeSmartFolder.rule);
        final autoTags = <String>[];
        for (final c in rule.conditions) {
          if (c.negate) continue;
          if (c.type == SmartConditionType.tag &&
              c.value != null &&
              c.value != '*') {
            final norm = TagUtils.normalize(c.value!);
            if (norm.isNotEmpty && !autoTags.contains(norm)) autoTags.add(norm);
          } else if (c.type == SmartConditionType.pinned &&
              rule.match == SmartMatchMode.all) {
            created.pinned = true;
          }
        }
        if (autoTags.isNotEmpty) created.tags = autoTags.join(' ');
        if (autoTags.isNotEmpty || created.pinned) lib.changed(created);
      }
      selected = created;
      if (view == SystemFolders.deleted ||
          view == 'tags' ||
          view.startsWith('#') ||
          view == SystemFolders.pinned ||
          view == SystemFolders.recent ||
          view == SystemFolders.checklist ||
          view == SystemFolders.attachments) {
        view = SystemFolders.all;
      }
      mobilePage = 2;
    });
  }

  String get heading => switch (view) {
    SystemFolders.all => lib.t('All Notes', 'Все заметки'),
    SystemFolders.quickNotes => lib.t('Quick Notes', 'Быстрые заметки'),
    SystemFolders.recent => lib.t('Recently Opened', 'Недавно открытые'),
    SystemFolders.pinned => lib.t('Pinned', 'Закреплённые'),
    SystemFolders.imported => lib.t('Imported Notes', 'Импортированные заметки'),
    SystemFolders.callRecordings =>
      lib.t('Call Recordings', 'Записи разговоров'),
    SystemFolders.deleted => lib.t('Recently Deleted', 'Недавно удалённые'),
    SystemFolders.checklist => lib.t('Checklists', 'Списки дел'),
    SystemFolders.attachments => lib.t('Attachments', 'Вложения'),
    'tags' => selectedTags.isEmpty
        ? lib.t('Tags', 'Теги')
        : selectedTags.join(' '),
    _ =>
      view.startsWith('#')
          ? view
          : lib.folders.where((f) => f.id == view).firstOrNull?.name ??
                lib.t('Notes', 'Заметки'),
  };
  Future<String?> askText(
    String title,
    String label, {
    String value = '',
  }) async {
    var current = value;
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 340,
          child: TextFormField(
            initialValue: value,
            onChanged: (v) => current = v,
            autofocus: true,
            decoration: InputDecoration(labelText: label),
            onFieldSubmitted: (v) {
              if (v.trim().isNotEmpty) Navigator.pop(context, v.trim());
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(lib.t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () {
              if (current.trim().isNotEmpty) {
                Navigator.pop(context, current.trim());
              }
            },
            child: Text(lib.t('Save', 'Сохранить')),
          ),
        ],
      ),
    );
  }

  bool _emptyingTrash = false;

  Future<void> _deleteAllTrash() async {
    if (_emptyingTrash || view != SystemFolders.deleted) return;
    final snapshot = {
      for (final n in lib.visible(SystemFolders.deleted, '')) n.id: n.deleted,
    };
    if (snapshot.isEmpty) return;
    setState(() => _emptyingTrash = true);
    try {
      await guard(() async {
        if (!await confirm(
          lib.t('Delete all notes forever?', 'Удалить все заметки навсегда?'),
          lib.t(
            'Notes: ${snapshot.length}. All notes in Recently Deleted will be permanently removed and cannot be recovered.'+
              (lib.googleDriveHasHistory?' Existing Google Drive revision history is not erased.':''),
            'Заметок: ${snapshot.length}. Все заметки в «Недавно удалённых» будут удалены навсегда без возможности восстановления.'+
              (lib.googleDriveHasHistory?' Ранее загруженная история Google Диска не стирается.':''),
          ),
        ) || !mounted) return;
        // Never delete a note that has been restored or newly trashed while
        // the confirmation dialog was open or while earlier items were saved.
        for (final entry in snapshot.entries) {
          final current = lib.notes.where((n) => n.id == entry.key).firstOrNull;
          if (current != null && !current.purged && current.deleted != null &&
              current.deleted == entry.value) {
            await lib.purge(current);
          }
        }
        if (mounted) {
          setState(() {
            if (selected != null && selected!.purged) selected = null;
          });
          clearMultiSelection();
        }
      });
    } finally {
      if (mounted) setState(() => _emptyingTrash = false);
    }
  }

  Future<bool> confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(lib.t('Cancel', 'Отмена')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(lib.t('Continue', 'Продолжить')),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> newFolder({String? parent, bool smart = false}) async {
    if (smart) {
      final result = await showSmartFolderDialog(context: context, lib: lib);
      if (result == null || !mounted) return;
      final f = await lib.createSmartFolder(result.name, result.rule);
      choose(f.id);
      return;
    }
    ({String name, bool makeSmart})? choice;
    if (AppMotion.useMobileMotion(context)) {
      choice = await showMobileNewFolderSheet(
        context: context,
        lib: lib,
        allowSmart: false,
      );
    } else {
      var folderName = '';
      choice = await AppMotion.showDialogAnimated<({String name, bool makeSmart})>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('new-folder-dialog'),
          title: Text(lib.t('New folder', 'Новая папка')),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  onChanged: (value) => folderName = value,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: lib.t('Name', 'Название'),
                  ),
                  onSubmitted: (v) {
                    if (v.trim().isNotEmpty) {
                      Navigator.pop(ctx, (name: v.trim(), makeSmart: false));
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(lib.t('Cancel', 'Отмена')),
            ),
            FilledButton(
              onPressed: () {
                if (folderName.trim().isNotEmpty) {
                  Navigator.pop(ctx, (name: folderName.trim(), makeSmart: false));
                }
              },
              child: Text(lib.t('Save', 'Сохранить')),
            ),
          ],
        ),
      );
    }
    if (choice == null || !mounted) return;
    if (choice.makeSmart) {
      final result = await showSmartFolderDialog(
        context: context,
        lib: lib,
        initialName: choice.name,
      );
      if (result == null || !mounted) return;
      final f = await lib.createSmartFolder(result.name, result.rule);
      choose(f.id);
      return;
    }
    final f = Folder(
      id: uid(),
      name: choice.name,
      parent: parent,
      rule: null,
    );
    lib.folders.add(f);
    await lib.folderSave(f);
    choose(f.id);
  }

  Future<void> folderAction(String action, Folder folder) async {
    switch (action) {
      case 'rename':
        final name = await askText(
          lib.t('Rename folder', 'Переименовать папку'),
          lib.t('Name', 'Название'),
          value: folder.name,
        );
        if (name != null) {
          folder.name = name;
          await lib.folderSave(folder);
        }
      case 'edit_smart':
        final result = await showSmartFolderDialog(
          context: context,
          lib: lib,
          initialName: folder.name,
          initialRule: SmartFolderRule.parse(folder.rule),
          editing: true,
        );
        if (result != null) {
          await lib.updateSmartFolder(
            folder,
            name: result.name,
            rule: result.rule,
          );
        }
      case 'convert_smart':
        final defaultSlug = TagUtils.slugForFolderName(folder.name);
        final defaultRule = SmartFolderRule(
          match: SmartMatchMode.all,
          conditions: [
            SmartCondition(type: SmartConditionType.tag, value: defaultSlug),
          ],
        );
        final result = await showSmartFolderDialog(
          context: context,
          lib: lib,
          initialName: folder.name,
          initialRule: defaultRule,
          converting: true,
          convertingFolderId: folder.id,
        );
        if (result != null) {
          folder.name = result.name;
          final sameDefault = result.rule.encode() == defaultRule.encode();
          await lib.convertFolderToSmart(
            folder,
            customRule: sameDefault ? null : result.rule,
          );
          choose(folder.id);
        }
      case 'nested':
        await newFolder(parent: folder.id);
      case 'move_root':
        await lib.moveFolder(folder, newParentId: null);
      case 'delete':
        final isSmart = folder.rule != null;
        if (await confirm(
          lib.t(
            isSmart ? 'Remove smart folder?' : 'Remove folder?',
            isSmart ? 'Удалить умную папку?' : 'Удалить папку?',
          ),
          lib.t(
            isSmart
                ? 'The smart folder will be removed. Your original notes will not be deleted.'
                : 'Its notes will move to Notes. Nested folders will also be removed.',
            isSmart
                ? 'Умная папка будет удалена. Исходные заметки сохранятся.'
                : 'Заметки переместятся в «Заметки». Вложенные папки также будут удалены.',
          ),
        )) {
          await lib.removeFolder(folder);
          choose('all');
        }
    }
  }

  Future<void> import() async {
    await guard(() async {
      final f = await Native.pick();
      if (f == null) return;
      final name = f['name'] as String;
      if (name.toLowerCase().endsWith('.folio')) {
        final archive = NotesBackup.decode(f['data'] as String);
        if (!mounted) return;
        final copies = await previewBackupImport(context, lib, archive);
        if (copies == null || !mounted) return;
        final result = await lib.importBackup(archive, restoreCopies: copies);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lib.t(
                'Added: ${result.newNotes} · Restored copies: ${result.restoredCopies}',
                'Добавлено: ${result.newNotes} · Восстановлено копий: ${result.restoredCopies}',
              ),
            ),
          ),
        );
      } else {
        final importedNote = lib.create(SystemFolders.imported, 'imported');
        final lowerName = name.toLowerCase();
        if (lowerName.endsWith('.md')) {
          final parsed = MarkdownImporter.parse(
            utf8.decode(base64Decode(f['data'])),
            fallbackTitle: name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
          );
          importedNote.title = parsed.title;
          importedNote.tags = parsed.tags;
          importedNote.blocks = parsed.blocks;
        } else if (lowerName.endsWith('.txt')) {
          importedNote.title = name.replaceFirst(RegExp(r'\.[^.]+$'), '');
          importedNote.blocks = [
            {
              'id': uid(),
              'type': 'text',
              'text': utf8.decode(base64Decode(f['data'])),
              'marks': [],
            },
          ];
        } else {
          importedNote.title = name;
          importedNote.blocks = [
            {'id': uid(), 'type': 'file', 'name': name, 'data': f['data']},
          ];
        }
        lib.changed(importedNote);
        setState(() {
          view = SystemFolders.imported;
          selected = importedNote;
          mobilePage = 2;
        });
      }
    });
  }

  Map<ShortcutActivator, Intent> _buildShortcuts() {
    final map = <ShortcutActivator, Intent>{
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyF,
        physicalKey: PhysicalKeyboardKey.keyF,
        control: true,
        shift: true,
      ): const _SearchIntent(),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.digit0,
        physicalKey: PhysicalKeyboardKey.digit0,
        control: true,
      ): const _FocusMainIntent(),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.arrowLeft,
        physicalKey: PhysicalKeyboardKey.arrowLeft,
        alt: true,
      ): const _NavBackIntent(),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.arrowRight,
        physicalKey: PhysicalKeyboardKey.arrowRight,
        alt: true,
      ): const _NavForwardIntent(),
      const SingleActivator(LogicalKeyboardKey.f2): const _RenameIntent(),
      const SingleActivator(LogicalKeyboardKey.f6): const _CyclePaneIntent(),
      const SingleActivator(LogicalKeyboardKey.escape): const _EscapeIntent(),
      const SingleActivator(
        LogicalKeyboardKey.f11,
        control: true,
        shift: true,
      ): const _WorkspaceFocusModeIntent(),
    };
    void bind(String id, Intent intent) {
      final act = ShortcutCodec.parse(lib.shortcutFor(id));
      if (act != null) map[act] = intent;
    }

    bind('newNote', const _NewIntent());
    bind('newFolder', const _NewFolderIntent());
    bind('duplicateNote', const _DuplicateIntent());
    bind('search', const _SearchIntent());
    bind('settings', const _SettingsIntent());
    bind('closeWindow', const _CloseWindowIntent());
    bind('quickNote', const _QuickNoteIntent());
    bind('toggleSidebar', const _ToggleSidebarIntent());
    bind('toggleFullscreen', const _ToggleFullscreenIntent());
    return map;
  }

  void _showMovedToTrashSnackBar(Note n) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final ctrl = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        content: Text(
          lib.t(
            'Moved to Recently Deleted',
            'Перемещено в недавно удалённые',
          ),
        ),
        action: SnackBarAction(
          label: lib.t('Undo', 'Отменить'),
          onPressed: () => lib.restore(n),
        ),
      ),
    );
    Timer(const Duration(seconds: 2), () {
      if (mounted) ctrl.close();
    });
  }

  Future<void> _showShortcutsDialog() async {
    await AppMotion.showDialogAnimated<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          key: const ValueKey('shortcuts-dialog'),
          titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          backgroundColor: Theme.of(ctx).colorScheme.surface,
          surfaceTintColor: Colors.transparent,
          title: Row(
            children: [
              const Icon(Icons.keyboard_rounded, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(lib.t('Keyboard shortcuts', 'Горячие клавиши')),
              ),
              TextButton(
                onPressed: () async {
                  await lib.resetShortcuts();
                  setDlg(() {});
                },
                child: Text(
                  lib.t('Reset defaults', 'Сбросить'),
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 500,
            height: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final group in [
                    (
                      ShortcutCategory.workspace,
                      lib.t('General', 'Основные'),
                    ),
                    (
                      ShortcutCategory.formatting,
                      lib.t('Formatting', 'Форматирование'),
                    ),
                  ]) ...[
                    Padding(
                      padding: EdgeInsets.only(
                        top: group.$1 == ShortcutCategory.workspace ? 0 : PanelSpacing.section,
                        bottom: 6,
                      ),
                      child: Text(
                        group.$2,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(ctx).colorScheme.primary,
                        ),
                      ),
                    ),
                    for (final spec in kShortcutSpecs)
                      if (spec.category == group.$1 &&
                          (!spec.isGlobal || Platform.isWindows))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  lib.t(spec.en, spec.ru),
                                  style: const TextStyle(fontSize: 13.5),
                                ),
                              ),
                              OutlinedButton(
                                key: ValueKey('shortcut-btn-${spec.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 7,
                                  ),
                                ),
                                onPressed: () async {
                                  final next = await _captureShortcutDialog(
                                    spec,
                                  );
                                  if (next != null) {
                                    await lib.setShortcut(spec.id, next);
                                    setDlg(() {});
                                  }
                                },
                                child: Text(
                                  lib.shortcutFor(spec.id).toLowerCase() ==
                                          'off'
                                      ? lib.t('Disabled', 'Отключено')
                                      : lib.shortcutFor(spec.id),
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(lib.t('Done', 'Готово')),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _captureShortcutDialog(ShortcutSpec spec) async {
    String? captured;
    String? conflictLabel;
    final focusNode = FocusNode();
    try {
      return await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlg) => Focus(
            focusNode: focusNode,
            autofocus: true,
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              if (event.logicalKey == LogicalKeyboardKey.escape) {
                Navigator.pop(ctx);
                return KeyEventResult.handled;
              }
              final combo = ShortcutCodec.formatFromEvent(event);
              if (combo != null) {
                final existing = kShortcutSpecs
                    .where(
                      (s) =>
                          s.id != spec.id &&
                          lib.shortcutFor(s.id).toLowerCase() ==
                              combo.toLowerCase(),
                    )
                    .firstOrNull;
                setDlg(() {
                  captured = combo;
                  conflictLabel = existing == null
                      ? null
                      : lib.t(existing.en, existing.ru);
                });
                return KeyEventResult.handled;
              }
              return KeyEventResult.handled;
            },
            child: AlertDialog(
              title: Text(lib.t(spec.en, spec.ru)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    lib.t(
                      'Press a new key combination:',
                      'Нажмите новое сочетание клавиш:',
                    ),
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                    ),
                    child: Text(
                      captured ??
                          (lib.shortcutFor(spec.id).toLowerCase() == 'off'
                              ? lib.t('Disabled', 'Отключено')
                              : lib.shortcutFor(spec.id)),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (conflictLabel != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      lib.t(
                        'Already used by: $conflictLabel',
                        'Уже используется для: $conflictLabel',
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(ctx).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                if (spec.isGlobal)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, 'off'),
                    child: Text(lib.t('Disable', 'Отключить')),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, spec.defaultCombo),
                  child: Text(lib.t('Default', 'По умолчанию')),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(lib.t('Cancel', 'Отмена')),
                ),
                FilledButton(
                  onPressed: captured == null
                      ? null
                      : () => Navigator.pop(ctx, captured),
                  child: Text(lib.t('Save', 'Сохранить')),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      focusNode.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    _pruneUnusedTagFilters();
    final cs = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= _wideBreakpoint;
    final medium = MediaQuery.sizeOf(context).width >= _phoneBreakpoint;
    final focusActive = _focusActive;
    // The editor can already paint during an interactive mobile swipe.
    // Protect the native window for a selected protected note in every pane.
    final showingProtected = selected?.locked == true;
    return ScreenCapturePolicy(
      protectedNote: showingProtected,
      russian: lib.ru,
      child: Shortcuts(
      shortcuts: _buildShortcuts(),
      child: Actions(
        actions: {
          _NewIntent: CallbackAction<_NewIntent>(
            onInvoke: (_) {
              newNote();
              return null;
            },
          ),
          _NewFolderIntent: CallbackAction<_NewFolderIntent>(
            onInvoke: (_) {
              newFolder();
              return null;
            },
          ),
          _DuplicateIntent: CallbackAction<_DuplicateIntent>(
            onInvoke: (_) {
              if (selected != null && selected!.deleted == null) {
                duplicateNote(selected!);
              }
              return null;
            },
          ),
          _SearchIntent: CallbackAction<_SearchIntent>(
            onInvoke: (_) {
              _openSearch();
              return null;
            },
          ),
          _SettingsIntent: CallbackAction<_SettingsIntent>(
            onInvoke: (_) {
              settings();
              return null;
            },
          ),
          _CloseWindowIntent: CallbackAction<_CloseWindowIntent>(
            onInvoke: (_) {
              Native.closeWindow();
              return null;
            },
          ),
          _FocusMainIntent: CallbackAction<_FocusMainIntent>(
            onInvoke: (_) {
              Native.focusMainWindow();
              return null;
            },
          ),
          _QuickNoteIntent: CallbackAction<_QuickNoteIntent>(
            onInvoke: (_) {
              Native.openQuickNote();
              return null;
            },
          ),
          _NavBackIntent: CallbackAction<_NavBackIntent>(
            onInvoke: (_) {
              navBack();
              return null;
            },
          ),
          _NavForwardIntent: CallbackAction<_NavForwardIntent>(
            onInvoke: (_) {
              navForward();
              return null;
            },
          ),
          _ToggleSidebarIntent: CallbackAction<_ToggleSidebarIntent>(
            onInvoke: (_) {
              toggleSidebar();
              return null;
            },
          ),
          _ToggleFullscreenIntent: CallbackAction<_ToggleFullscreenIntent>(
            onInvoke: (_) {
              toggleFullscreen();
              return null;
            },
          ),
          _WorkspaceFocusModeIntent: CallbackAction<_WorkspaceFocusModeIntent>(
            onInvoke: (_) {
              _toggleFocusMode();
              return null;
            },
          ),
          _RenameIntent: CallbackAction<_RenameIntent>(
            onInvoke: (_) {
              renameCurrentTarget();
              return null;
            },
          ),
          _CyclePaneIntent: CallbackAction<_CyclePaneIntent>(
            onInvoke: (_) {
              cyclePaneFocus();
              return null;
            },
          ),
          _EscapeIntent: CallbackAction<_EscapeIntent>(
            onInvoke: (_) {
              if (_workspaceVoice.phase != VoiceCapturePhase.idle) {
                unawaited(_cancelVoiceHold());
              } else if (focusActive) {
                _exitFocusModeByEscape();
              } else if (isFullscreen) {
                Native.toggleFullscreen(enabled: false);
              } else if (selectedIds.isNotEmpty || selectMode) {
                clearMultiSelection();
              } else if (searchFocus.hasFocus && query.isNotEmpty) {
                search.clear();
                setState(() => query = '');
              } else {
                listFocus.requestFocus();
              }
              return null;
            },
          ),
        },
        child: Focus(
          focusNode: _workspaceFocus,
          autofocus: Platform.isWindows,
          skipTraversal: true,
          child: PopScope(
          canPop: !_voiceBackBlocked && (medium || mobilePage == 0),
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop && _voiceBackBlocked) {
              unawaited(_cancelVoiceHold());
              return;
            }
            if (!didPop && !medium) {
              FocusManager.instance.primaryFocus?.unfocus();
              AppMotion.hapticSelection();
              if (mobilePage == 2 && _returnFromBacklink()) return;
              setState(() {
                if (mobilePage == 2) {
                  _quickNoteBanner = false;
                }
                mobilePage = mobilePage == 2 ? 1 : 0;
              });
            }
          },
          child: Scaffold(
            body: SafeArea(
              child: Stack(children: [
              Column(
                children: [
                  if (medium)
                    Container(
                      height: 46,
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow,
                        border: Border(
                          bottom: BorderSide(
                            color: cs.outlineVariant.withValues(alpha: .45),
                          ),
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          if (focusActive)
                            TextButton.icon(
                              key: const ValueKey('workspace-focus-mode'),
                              onPressed: _toggleFocusMode,
                              icon: const Icon(Icons.close_rounded, size: 20),
                              label: Text(lib.t('Exit focus mode', 'Выйти из фокуса')),
                            )
                          else const FocusBrand(),
                          const Spacer(),
                          AnimatedSwitcher(
                            duration: AppMotion.duration(context, AppMotion.fast),
                            child: lib.saving
                                ? Padding(
                                    key: const ValueKey('saving-indicator'),
                                    padding: const EdgeInsets.only(right: 10),
                                    child: Text(
                                      lib.t('Saving…', 'Сохранение…'),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          if (!focusActive) ...[
                          IconButton(
                            key: const ValueKey('workspace-focus-mode'),
                            tooltip: lib.t('Focus mode', 'Режим фокуса'),
                            onPressed: _canFocusWorkspace ? _toggleFocusMode : null,
                            icon: const Icon(Icons.center_focus_strong_outlined, size: 20),
                          ),
                          _SyncStatusDot(
                            key: const ValueKey('sync-status-dot-desktop'),
                            lib: lib,
                            onTap: () {
                              if (!lib.hasActiveSyncConfig) {
                                settings();
                                return;
                              }
                              AppMotion.hapticSelection();
                              lib.syncSilent();
                            },
                            onLongPress: settings,
                          ),
                          PopupMenuButton<String>(
                            key: const ValueKey('workspace-more-menu'),
                            tooltip: lib.t('More', 'Ещё'),
                            icon: const Icon(AppIcons.more, size: 20),
                            onSelected: (v) async {
                              switch (v) {
                                 case 'new_note':
                                   newNote();
                                 case 'folder_section':
                                   await _toggleFolderSection();
                                case 'quick_note':
                                  await Native.openQuickNote();
                                case 'fullscreen':
                                  await toggleFullscreen();
                                case 'settings':
                                  await settings();
                                case 'join_collaboration':
                                  await guard(_joinSharedNote);
                              }
                            },
                            itemBuilder: (_) => [
                              if (Theme.of(context).platform != TargetPlatform.windows) ...[
                               PopupMenuItem(
                                 height: PanelSpacing.target(context),
                                 key: const ValueKey('workspace-new-note'),
                                 value: 'new_note',
                                 child: Row(
                                   children: [
                                     const FolioIcon(FolioGlyph.compose, size: 18),
                                     const SizedBox(width: 10),
                                     Flexible(child: Text(lib.t('New note', 'Новая заметка'))),
                                   ],
                                 ),
                               ),
                               CheckedPopupMenuItem(
                                 height: PanelSpacing.target(context),
                                 key: const ValueKey('workspace-folders-visibility'),
                                 value: 'folder_section',
                                 checked: !_foldersCollapsed,
                                 child: Text(lib.t('Folder section', 'Раздел папок')),
                               ),
                              ],
                              if (Platform.isWindows)
                                PopupMenuItem(
                                  height: PanelSpacing.target(context),
                                  value: 'quick_note',
                                  child: Row(
                                    children: [
                                      Icon(AppIcons.quickNote, size: 18, color: cs.primary),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          lib.t(
                                            'Quick Note',
                                            'Быстрая заметка',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              if (Theme.of(context).platform != TargetPlatform.windows)
                              PopupMenuItem(
                                height: PanelSpacing.target(context),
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
                                     Flexible(
                                       child: Text(
                                         isFullscreen
                                             ? lib.t('Exit fullscreen', 'Выйти из полного экрана')
                                             : lib.t('Fullscreen', 'Полноэкранный режим'),
                                       ),
                                     ),
                                  ],
                                ),
                              ),
                              if (Platform.isWindows || Theme.of(context).platform != TargetPlatform.windows)
                               const PopupMenuDivider(),
                               PopupMenuItem(
                                 height: PanelSpacing.target(context),
                                 value: 'join_collaboration',
                                 child: Row(
                                   children: [
                                     const Icon(AppIcons.link, size: 18),
                                     const SizedBox(width: 10),
                                      Flexible(child: Text(lib.t(
                                        'Open shared note…', 'Открыть общую заметку…',
                                      ))),
                                   ],
                                 ),
                               ),
                               PopupMenuItem(
                                 height: PanelSpacing.target(context),
                                value: 'settings',
                                child: Row(
                                  children: [
                                    const Icon(AppIcons.settings, size: 18),
                                    const SizedBox(width: 10),
                                    Flexible(child: Text(
                                      lib.t(
                                        'Settings',
                                        'Настройки',
                                      ),
                                    )),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          ],
                        ],
                      ),
                    ),
                  if (lib.status.isNotEmpty)
                    MaterialBanner(
                      content: Text(lib.status),
                      actions: [
                        TextButton(
                          onPressed: () {
                            if (lib.saveFailed) {
                              lib.retrySaving();
                            } else {
                              lib.clearStatus();
                            }
                          },
                          child: Text(
                            lib.saveFailed
                                ? lib.t('Retry saving', 'Повторить сохранение')
                                : lib.t('Dismiss', 'Закрыть'),
                          ),
                        ),
                      ],
                    ),
                  Expanded(
                    child: wide
                        ? LayoutBuilder(builder: (_, box) => _wideWorkspace(box, focusActive: focusActive))
                        : medium
                        ? LayoutBuilder(builder: (_, box) => _compactWorkspace(box, focusActive: focusActive))
                        : MobileNavStack(
                            page: mobilePage,
                            foldersBuilder: (_) => sidebar(),
                            listBuilder: (_) =>
                                view == SystemFolders.attachments
                                    ? AttachmentsCatalogView(
                                        lib: lib,
                                        onBackToFolders: () => setState(() {
                                          mobilePage = 0;
                                        }),
                                        onOpenSourceNote: (n) {
                                          choose(SystemFolders.all);
                                          _selectNoteSingle(n, phone: true);
                                        },
                                        onError: error,
                                      )
                                    : noteList(),
                            editorBuilder: (_) => detail(),
                            canGoToEditor: () =>
                                _openSwipeNoteId.value == null &&
                                (selected ?? lib.resolveLastOpenedNote()) !=
                                    null,
                            onPrepareEditor: () {
                              final target =
                                  selected ?? lib.resolveLastOpenedNote();
                              if (target != null && selected?.id != target.id) {
                                lib.ensureNoteAttachmentsLoaded(target);
                                setState(() => selected = target);
                              }
                            },
                            onPageChanged: (nextPage) {
                              if (nextPage == 2) {
                                final target =
                                    selected ?? lib.resolveLastOpenedNote();
                                if (target != null) {
                                  _selectNoteSingle(target, phone: true);
                                }
                              } else {
                                if (mobilePage == 2) {
                                  FocusManager.instance.primaryFocus?.unfocus();
                                }
                                setState(() {
                                  if (nextPage != 2) {
                                    _quickNoteBanner = false;
                                  }
                                  mobilePage = nextPage;
                                });
                              }
                            },
                          ),
                  ),
                ],
              ),
              Positioned.fill(child: _voiceCaptureOverlay(!medium)),
              ]),
            ),
          ),
        ),
        ),
      ),
      ),
    );
  }

  final searchFocus = FocusNode();
  ButtonStyle _sidebarIconStyle(bool phone, {double phoneSize = 44}) => IconButton.styleFrom(
    fixedSize: Size.square(phone ? phoneSize : 32),
    minimumSize: Size.square(phone ? phoneSize : 32),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
  Widget? _globalTags({bool desktop = false}) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final tags = lib.tags();
    if (tags.isEmpty) return null;
    final header = Padding(
      padding: EdgeInsets.fromLTRB(
        16, desktop || phone ? 1 : 6, 10, 1,
      ),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('tag-colors'),
            tooltip: lib.t('Tag colors', 'Цвета тегов'),
            onPressed: _chooseTagColor,
            style: _sidebarIconStyle(phone, phoneSize: 48).copyWith(
              foregroundColor: WidgetStatePropertyAll(cs.onSurfaceVariant),
            ),
            icon: const Icon(Icons.palette_outlined, size: 17),
          ),
          Expanded(
            child: Text(
              lib.t('Tags', 'Теги'),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          if (selectedTags.isNotEmpty) ...[
            IconButton(
              key: const ValueKey('tag-bulk-delete'),
              tooltip: lib.t('Delete selected tags', 'Удалить выбранные теги'),
              icon: Icon(Icons.delete_outline, size: 16, color: cs.error),
              style: _sidebarIconStyle(phone),
              onPressed: _bulkDeleteSelectedTags,
            ),
            IconButton(
              key: const ValueKey('tag-filter-clear'),
              tooltip: lib.t('Clear tag filter', 'Сбросить фильтр тегов'),
              icon: const Icon(Icons.close, size: 16),
              style: _sidebarIconStyle(phone),
              onPressed: () => choose(SystemFolders.all),
            ),
          ],
          IconButton(
            key: const ValueKey('global-tags-toggle'),
            tooltip: lib.showGlobalTags
                ? lib.t('Collapse tags', 'Свернуть теги')
                : lib.t('Expand tags', 'Развернуть теги'),
            onPressed: () => guard(() => lib.preference(
              'showGlobalTags',
              (!lib.showGlobalTags).toString(),
            )),
            style: _sidebarIconStyle(phone, phoneSize: 48),
            icon: Icon(
              lib.showGlobalTags ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 20,
            ),
          ),
        ],
      ),
    );
    final contents = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (selectedTags.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 16, 4),
            child: Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  key: const ValueKey('tag-match-all'),
                  label: Text(lib.t('All (AND)', 'Все (И)')),
                  labelStyle: const TextStyle(fontSize: 11.5),
                  visualDensity: VisualDensity.compact,
                  selected: lib.tagMatchMode != 'any',
                  onSelected: (_) => lib.preference('tagMatchMode', 'all'),
                ),
                ChoiceChip(
                  key: const ValueKey('tag-match-any'),
                  label: Text(lib.t('Any (OR)', 'Любой (ИЛИ)')),
                  labelStyle: const TextStyle(fontSize: 11.5),
                  visualDensity: VisualDensity.compact,
                  selected: lib.tagMatchMode == 'any',
                  onSelected: (_) => lib.preference('tagMatchMode', 'any'),
                ),
              ],
            ),
          ),
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(phone ? 20 : 16, 2, 16, 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final tag in tags)
                TagPill(
                  key: ValueKey('sidebar-tag-$tag'),
                  tag: tag,
                  selected: selectedTags.contains(tag) || view == tag,
                  onTap: () => toggleTagFilter(tag),
                  onSecondaryTapDown: (d) => _showTagMenu(tag, d.globalPosition),
                  onLongPressStart: (d) => _showTagMenu(tag, d.globalPosition),
                ),
            ],
          ),
        ),
      ],
    );
    if (!desktop) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, if (lib.showGlobalTags) contents],
      );
    }
    return DecoratedBox(
      key: const ValueKey('focus-tags-footer'),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        border: Border(top: BorderSide(color: cs.outlineVariant)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (lib.showGlobalTags)
            Flexible(
              child: Scrollbar(
                controller: _tagsScroll,
                child: SingleChildScrollView(
                  controller: _tagsScroll,
                  primary: false,
                  physics: AppMotion.scrollPhysics(context, alwaysScrollable: false),
                  child: contents,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // The actual device setting is written asynchronously. Keep the latest
  // requested state visible immediately while serializing its persistence.
  bool? _systemFoldersTarget;
  bool _systemFoldersWriting = false;
  bool get _systemFoldersExpanded =>
      _systemFoldersTarget ?? lib.showSystemFolders;

  void _toggleSystemFolders() {
    setState(() => _systemFoldersTarget = !_systemFoldersExpanded);
    if (!_systemFoldersWriting) unawaited(_persistSystemFolders());
  }

  Future<void> _persistSystemFolders() async {
    _systemFoldersWriting = true;
    try {
      while (mounted && _systemFoldersTarget != null) {
        final desired = _systemFoldersTarget!;
        if (desired == lib.showSystemFolders) break;
        try {
          await lib.preference('showSystemFolders', desired.toString());
        } catch (e) {
          error(e);
        }
        // If another tap arrived during the write, apply its latest intent
        // next; otherwise settle to the durable value (including rollback).
        if (_systemFoldersTarget == desired) break;
      }
    } finally {
      _systemFoldersWriting = false;
      if (mounted) setState(() => _systemFoldersTarget = null);
    }
  }

  Widget sidebar({bool includeTags = true}) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final tags = includeTags ? _globalTags() : null;
    Widget group(List<Widget> children) => Container(
      margin: EdgeInsets.symmetric(horizontal: phone ? 16 : 10),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: AppRadii.brSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    return Focus(
      focusNode: sidebarFocus,
      child: Container(
        decoration: BoxDecoration(
          color: phone ? cs.surface : cs.surfaceContainerLow,
        ),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (phone) ...[
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 12, 0),
              child: Row(children: [
                const Expanded(child: FocusBrand(phone: true)),
                  if (lib.hasActiveSyncConfig)
                    _SyncStatusDot(
                      key: const ValueKey('sync-status-dot-folders'),
                      lib: lib,
                      compact: false,
                      onTap: () {
                        AppMotion.hapticSelection();
                        lib.syncSilent();
                      },
                      onLongPress: settings,
                    ),
                PopupMenuButton<String>(
                  key: const ValueKey('folders-more-menu'),
                  icon: const Icon(AppIcons.more),
                  tooltip: lib.t('More', 'Ещё'),
                  onSelected: (value) {
                    if (value == 'collaboration') guard(_joinSharedNote);
                    if (value == 'settings') settings();
                    if (value == 'new') newNote();
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'new', child: Text(lib.t('New note', 'Новая заметка'))),
                    PopupMenuItem(value: 'collaboration', child: Text(lib.t('Open shared note…', 'Открыть общую заметку…'))),
                    PopupMenuItem(value: 'settings', child: Text(lib.t('Settings', 'Настройки'))),
                  ],
                ),
              ]),
            ),
            _searchField(launcher: true),
          ],
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(phone ? 20 : 18, phone ? 3 : 0, 12, 1),
            child: Row(children: [
              Expanded(child: Text(
                lib.t('Folders', 'Папки'), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: phone ? 21 : 16, fontWeight: FontWeight.w700,
                    letterSpacing: -.3))),
              PopupMenuButton<String>(
                key: const ValueKey('root-folder-create'),
                tooltip: lib.t('New folder', 'Новая папка'),
                style: _sidebarIconStyle(phone),
                icon: const Icon(Icons.add, size: 21),
                onSelected: (value) => guard(() => newFolder(smart: value == 'smart')),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    key: const ValueKey('root-folder-create-ordinary'),
                    height: PanelSpacing.target(context),
                    value: 'ordinary',
                    child: Text(lib.t('Ordinary folder', 'Обычная папка')),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('root-folder-create-smart'),
                    height: PanelSpacing.target(context),
                    value: 'smart',
                    child: Text(lib.t('Smart folder', 'Смарт-папка')),
                  ),
                ],
              ),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _foldersScroll,
              primary: false,
              physics: AppMotion.scrollPhysics(context),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  group([
                    nav(
                      SystemFolders.all,
                      AppIcons.allNotes,
                      lib.t('All Notes', 'Все заметки'),
                    ),
                    nav(
                      SystemFolders.quickNotes,
                      AppIcons.quickNote,
                      lib.t('Quick Notes', 'Быстрые заметки'),
                    ),
                  ]),

                  DragTarget<_FolderDrag>(
                    onWillAcceptWithDetails: (d) {
                      final f = lib.folders
                          .where((x) => x.id == d.data.folderId)
                          .firstOrNull;
                      return f != null && f.parent != null;
                    },
                    onAcceptWithDetails: (d) {
                      final f = lib.folders
                          .where((x) => x.id == d.data.folderId)
                          .firstOrNull;
                      if (f != null) {
                        guard(() => lib.moveFolder(f, newParentId: null));
                      }
                    },
                    builder: (context, candidates, _) => Container(
                      color: candidates.isNotEmpty
                          ? cs.primary.withValues(alpha: .16)
                          : null,
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 12, 0),
                      // Root drag target keeps its original hit area; folder
                      // creation (including smart folders) lives in the + dialog.
                      constraints: BoxConstraints(minHeight: phone ? 44 : 32),
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(lib.t('On My Device', 'На устройстве'),
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant)),
                    ),
                  ),
                  group([
                    ...() {
                      final roots = lib
                          .childFolders(null)
                          .where((f) => f.id != SystemFolders.notes)
                          .toList();
                      return [
                        for (int i = 0; i < roots.length; i++)
                          folderRow(roots[i], 0,
                            parentId: null, insertIndex: i,
                            last: i == roots.length - 1),
                      ];
                    }(),
                  ]),
                  if (tags != null) tags,
                  SystemFoldersToggle(
                    expanded: _systemFoldersExpanded,
                    phone: phone,
                    label: lib.t('System folders', 'Системные папки'),
                    onTap: _toggleSystemFolders,
                  ),
                  SystemFoldersReveal(
                    expanded: _systemFoldersExpanded,
                    child: group([
                        nav(
                          SystemFolders.recent,
                          AppIcons.recent,
                          lib.t('Recently Opened', 'Недавно открытые'),
                          smart: true,
                        ),
                        nav(
                          SystemFolders.pinned,
                          AppIcons.pinned,
                          lib.t('Pinned', 'Закреплённые'),
                        ),
                        nav(
                          SystemFolders.imported,
                          AppIcons.imported,
                          lib.t('Imported Notes', 'Импортированные заметки'),
                          smart: true,
                        ),
                        if (lib.hasCallRecordings)
                          nav(
                            SystemFolders.callRecordings,
                            AppIcons.call,
                            lib.t('Call Recordings', 'Записи разговоров'),
                            smart: true,
                          ),
                        nav(
                          SystemFolders.checklist,
                          AppIcons.checklist,
                          lib.t('Checklists', 'Списки дел'),
                          smart: true,
                        ),
                        nav(
                          SystemFolders.attachments,
                          AppIcons.attachments,
                          lib.t('Attachments', 'Вложения'),
                          smart: true,
                        ),
                        nav(
                          SystemFolders.deleted,
                          AppIcons.trash,
                          lib.t('Recently Deleted', 'Недавно удалённые'),
                        ),
                      ]),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          // Android already has search, All Notes and settings above.
          // Preserve the existing tabs in narrow desktop windows.
          if (phone && Theme.of(context).platform != TargetPlatform.android)
            FocusMobileNav(
              key: const ValueKey('focus-bottom-nav'),
              lib: lib, settings: settings,
              folders: () {
                if (_foldersScroll.hasClients) _foldersScroll.animateTo(
                  0, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
              },
              onNotes: () => choose(SystemFolders.all),
              onSearch: () => _openSearch(all: true),
            ),
        ],
      ),
    ),
    );
  }

  Widget _folderReorderSlot(String? parentId, int insertIndex) {
    final activeDrag = _draggingFolderId != null;
    final cs = Theme.of(context).colorScheme;
    return IgnorePointer(
      ignoring: !activeDrag,
      child: DragTarget<_FolderDrag>(
        hitTestBehavior: HitTestBehavior.opaque,
        key: ValueKey('folder-slot-${parentId ?? 'root'}-$insertIndex'),
        onWillAcceptWithDetails: (d) {
          final dragged = lib.folders
              .where((x) => x.id == d.data.folderId)
              .firstOrNull;
          if (dragged == null || dragged.id == 'notes') return false;
          if (dragged.rule != null && parentId != null) return false;
          if (parentId != null &&
              (parentId == dragged.id ||
                  lib.isDescendantFolder(parentId, dragged.id))) {
            return false;
          }
          return true;
        },
        onAcceptWithDetails: (d) {
          final dragged = lib.folders
              .where((x) => x.id == d.data.folderId)
              .firstOrNull;
          if (dragged != null) {
            AppMotion.hapticSelection();
            guard(
              () => lib.moveFolderToPosition(
                dragged,
                parentId: parentId,
                targetIndex: insertIndex,
              ),
            );
          }
        },
        builder: (context, candidates, _) {
          final hovering = candidates.isNotEmpty;
          return SizedBox.expand(
            child: Align(
              alignment: Alignment.center,
              child: hovering
                  ? Container(
                      key: const ValueKey('folder-reorder-indicator'),
                      height: 3.5,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: cs.primary,
                        borderRadius: AppRadii.brPill,
                      ),
                    )
                  : null,
            ),
          );
        },
      ),
    );
  }

  Widget folderRow(
    Folder f,
    int depth, {
    required String? parentId,
    required int insertIndex,
    required bool last,
  }) {
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final touchFolders = PanelSpacing.touch(context) || phone;
    final children = lib.childFolders(f.id);
    final cs = Theme.of(context).colorScheme;
    final isMovable = f.id != 'notes';
    void dragStarted() => setState(() => _draggingFolderId = f.id);
    void dragEnded(DraggableDetails _) {
      if (mounted) setState(() => _draggingFolderId = null);
    }

    final feedback = Material(
      elevation: 8,
      borderRadius: AppRadii.brMd,
      color: Theme.of(context).colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: (MediaQuery.sizeOf(context).width - 48).clamp(
              120.0,
              320.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                f.rule != null ? AppIcons.smartFolder : AppIcons.folder,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  f.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    Widget row = DragTarget<Object>(
      key: ValueKey('folder-drop-${f.id}'),
      onWillAcceptWithDetails: (d) {
        if (f.rule != null) return false;
        if (d.data is _NoteDrag) return true;
        if (d.data is _FolderDrag) {
          final dragged = lib.folders
              .where((x) => x.id == (d.data as _FolderDrag).folderId)
              .firstOrNull;
          if (dragged == null || dragged.rule != null) return false;
          return dragged.id != f.id &&
              !lib.isDescendantFolder(f.id, dragged.id);
        }
        return false;
      },
      onAcceptWithDetails: (d) {
        if (d.data is _NoteDrag) {
          final ids = (d.data as _NoteDrag).noteIds;
          final items = lib.notes.where((n) => ids.contains(n.id)).toList();
          lib.bulkMove(items, f.id);
          clearMultiSelection();
          setState(() {});
        } else if (d.data is _FolderDrag) {
          final dragged = lib.folders
              .where((x) => x.id == (d.data as _FolderDrag).folderId)
              .firstOrNull;
          if (dragged != null && dragged.rule == null) {
            collapsed.remove(f.id);
            guard(() => lib.moveFolder(dragged, newParentId: f.id));
          }
        }
      },
      builder: (context, candidates, rejected) {
        final hovering = candidates.isNotEmpty;
        Widget body = nav(
          f.id,
          f.rule != null ? Icons.auto_awesome_outlined : Icons.folder_outlined,
          f.id == 'notes' ? lib.t('Notes', 'Заметки') : f.name,
          depth: depth,
          folder: f,
          hasChildren: children.isNotEmpty,
        );
        // Paint the nesting highlight without adding border padding; every
        // folder row keeps the same bounds even while a target is highlighted.
        return Container(
          decoration: hovering
              ? BoxDecoration(
                  color: cs.primary.withValues(alpha: .18),
                  borderRadius: BorderRadius.circular(8),
                )
              : null,
          foregroundDecoration: hovering
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: .65),
                    width: 1.2,
                  ),
                )
              : null,
          child: body,
        );
      },
    );
    if (touchFolders && isMovable) {
      row = HoldMoveDraggable<_FolderDrag>(
        key: ValueKey('folder-hold-${f.id}'),
        data: _FolderDrag(f.id),
        feedback: feedback,
        childWhenDragging: Opacity(opacity: .45, child: row),
        onHold: () {
          if (mounted && !f.removed && lib.folders.contains(f)) {
            _showFolderBottomSheet(f);
          }
        },
        onDragStarted: dragStarted,
        onDragEnd: dragEnded,
        child: row,
      );
    }
    if (!touchFolders && isMovable) {
      row = Draggable<_FolderDrag>(
        data: _FolderDrag(f.id),
        maxSimultaneousDrags: 1,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        childWhenDragging: Opacity(opacity: .45, child: row),
        onDragStarted: dragStarted,
        onDragEnd: dragEnded,
        child: row,
      );
    }
    // Invisible hit zones lie on top of existing row edges: no new vertical
    // space, no animated gaps, and the row's center remains a nesting target.
    row = Stack(
      children: [
        row,
        PositionedDirectional(
          start: 16.0 + depth.clamp(0, 4) * 10.0,
          end: 16,
          top: 0,
          height: 10,
          child: _folderReorderSlot(parentId, insertIndex),
        ),
        if (last)
          PositionedDirectional(
            start: 16.0 + depth.clamp(0, 4) * 10.0,
            end: 16,
            bottom: 0,
            height: 10,
            child: _folderReorderSlot(parentId, insertIndex + 1),
          ),
      ],
    );
    return Column(
      children: [
        row,
        AnimatedSize(
          duration: AppMotion.duration(context, AppMotion.normal),
          curve: AppMotion.iosCurve,
          alignment: Alignment.topCenter,
          child: !collapsed.contains(f.id) && children.isNotEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int i = 0; i < children.length; i++)
                      folderRow(
                        children[i],
                        depth + 1,
                        parentId: f.id,
                        insertIndex: i,
                        last: i == children.length - 1,
                      ),
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
  Widget nav(
    String id,
    IconData icon,
    String name, {
    int depth = 0,
    Folder? folder,
    bool hasChildren = false,
    bool smart = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final active = view == id;
    final count = lib.countForView(id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: .5),
      child: GestureDetector(
        onSecondaryTapDown: (folder != null && folder.id != 'notes')
            ? (d) async {
                final action = await showMenu<String>(
                  context: context,
                  position: RelativeRect.fromLTRB(
                    d.globalPosition.dx,
                    d.globalPosition.dy,
                    d.globalPosition.dx,
                    d.globalPosition.dy,
                  ),
                  items: [
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'rename',
                      child: Text(lib.t('Rename (F2)', 'Переименовать (F2)')),
                    ),
                    if (folder.rule != null)
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'edit_smart',
                        child: Text(
                          lib.t('Edit Smart Folder…', 'Настроить критерии…'),
                        ),
                      ),
                    if (folder.rule == null) ...[
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'nested',
                        child: Text(
                          lib.t('Add subfolder', 'Добавить подпапку'),
                        ),
                      ),
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'convert_smart',
                        child: Text(
                          lib.t(
                            'Convert to Smart Folder…',
                            'Преобразовать в умную папку…',
                          ),
                        ),
                      ),
                    ],
                    if (folder.parent != null && folder.rule == null)
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'move_root',
                        child: Text(
                          lib.t('Move to top level', 'На верхний уровень'),
                        ),
                      ),
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'delete',
                      child: Text(
                        lib.t('Remove folder', 'Удалить папку'),
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                );
                if (action != null && mounted) {
                  await guard(() => folderAction(action, folder));
                }
              }
            : null,
        child: AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.fast),
          curve: AppMotion.enterCurve,
          decoration: BoxDecoration(
            color: active
                ? cs.primary.withValues(alpha: .17)
                : Colors.transparent,
            borderRadius: AppRadii.brSm,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: AppRadii.brSm,
            child: Semantics(
              selected: active,
              button: true,
              onLongPress: folder != null && folder.id != SystemFolders.notes
                  ? () => _showFolderBottomSheet(folder) : null,
              child: InkWell(
              key: ValueKey('sidebar-nav-$id'),
              borderRadius: AppRadii.brSm,
              onTap: () {
                sidebarFocus.requestFocus();
                choose(id);
              },
              child: LayoutBuilder(builder: (context, box) {
                final maxIndent = (box.maxWidth * .12).clamp(10.0, 42.0);
                return ConstrainedBox(
                  constraints: BoxConstraints(minHeight: phone ? 44 : 30),
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      10 + (depth * 10.0).clamp(0, maxIndent),
                      phone ? 6 : 4, 8, phone ? 6 : 4,
                    ),
                    child: Row(
                  children: [
                    if (hasChildren)
                      Semantics(
                        button: true,
                        label: collapsed.contains(id) ? lib.t('Expand folder', 'Развернуть папку') : lib.t('Collapse folder', 'Свернуть папку'),
                        child: GestureDetector(
                        key: ValueKey('sidebar-folder-expand-$id'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() {
                          if (!collapsed.add(id)) collapsed.remove(id);
                        }),
                        child: SizedBox(width: phone ? 30 : 20, height: phone ? 28 : 20,
                        child: Center(child: AnimatedRotation(
                          turns: collapsed.contains(id)
                              ? (Directionality.of(context) == TextDirection.rtl ? .25 : -.25)
                              : 0.0,
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.enterCurve,
                          child: Icon(
                            AppIcons.expandMore,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                        ))),
                        ),
                      ),
                Icon(
                  icon,
                  size: phone ? 22 : 19,
                  color: active && cs.brightness == Brightness.dark
                      ? cs.primary
                      : smart ? cs.onSurfaceVariant : cs.onSurface,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: phone ? 17 : 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth * .22),
                  child: Text(
                  '$count', key: ValueKey('sidebar-count-$id'),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: phone ? 16 : 12,
                    color: cs.onSurfaceVariant,
                  ),
                )),

              ],
            ),
          ),
        );
      }),
      ),
      ),
      ),
      ),
      ),
    );
  }

  String dateGroup(Note note, {NoteGroupingCriterion? criterion}) {
    if (note.pinned && (criterion!=null || view != SystemFolders.recent)) {
      return lib.t('Pinned', 'Закреплённые');
    }
    final sortCfg = lib.effectiveSort(view);
    if (criterion==null && sortCfg.by == 'title' && view != SystemFolders.recent) {
      return lib.t('Notes', 'Заметки');
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final ts = criterion==NoteGroupingCriterion.created ? note.created
        : criterion==NoteGroupingCriterion.updated ? note.updated
        : view == SystemFolders.recent ? (note.openedAt ?? note.updated)
        : (sortCfg.by == 'created' ? note.created : note.updated);
    final date = DateTime.fromMillisecondsSinceEpoch(ts);
    if (!date.isBefore(today)) return lib.t('Today', 'Сегодня');
    if (!date.isBefore(DateTime(now.year,now.month,now.day-1))) {
      return lib.t('Yesterday', 'Вчера');
    }
    if (!date.isBefore(DateTime(now.year,now.month,now.day-7))) {
      return lib.t('Previous 7 Days', 'Последние 7 дней');
    }
    if (!date.isBefore(DateTime(now.year,now.month,now.day-30))) {
      return lib.t('Previous 30 Days', 'Последние 30 дней');
    }
    if (date.year == now.year) {
      final months = lib.ru
          ? const [
              'Январь',
              'Февраль',
              'Март',
              'Апрель',
              'Май',
              'Июнь',
              'Июль',
              'Август',
              'Сентябрь',
              'Октябрь',
              'Ноябрь',
              'Декабрь',
            ]
          : const [
              'January',
              'February',
              'March',
              'April',
              'May',
              'June',
              'July',
              'August',
              'September',
              'October',
              'November',
              'December',
            ];
      return months[date.month - 1];
    }
    return '${date.year}';
  }

  static const IconData _noteGroupingIcon = Icons.sort_rounded;
  bool _groupingDialogOpen = false;

  Future<void> _openNoteGrouping() async {
    if (!mounted || _groupingDialogOpen) return;
    final targetView = view;
    _groupingDialogOpen = true;
    try {
      final choice = await showNoteGroupingDialog(context,
        russian: lib.ru, initial: lib.groupingForDialog(targetView));
      if (choice != null && mounted && view == targetView) {
        await guard(() => lib.setGroupingForView(targetView, choice));
      }
    } finally {
      _groupingDialogOpen = false;
    }
  }

  Widget noteList({bool independentColumn = false}) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final currentFolder = lib.folders
        .where((f) => f.id == view && !f.removed)
        .firstOrNull;
    final parentFolder = currentFolder?.parent != null
        ? lib.folders
              .where((f) => f.id == currentFolder!.parent && !f.removed)
              .firstOrNull
        : null;
    final qLower = query.trim().toLowerCase();
    final subFolders = (currentFolder != null &&
            currentFolder.rule == null &&
            currentFolder.id != SystemFolders.notes)
        ? lib
              .childFolders(currentFolder.id)
              .where(
                (f) => qLower.isEmpty || f.name.toLowerCase().contains(qLower),
              )
              .toList()
        : const <Folder>[];
    final hasSubfolders = subFolders.isNotEmpty;
    final notes = lib.listVisible(view,query,
      selectedTags: selectedTags.isEmpty ? null : selectedTags);
    final groupMode = lib.effectiveGroup(view);
    final multiItems = _multiSelectedNotes;
    return Focus(
      focusNode: listFocus,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (searchFocus.hasFocus) return KeyEventResult.ignored;
        if (HardwareKeyboard.instance.isControlPressed &&
            (event.logicalKey == LogicalKeyboardKey.keyA ||
                event.physicalKey == PhysicalKeyboardKey.keyA) &&
            listFocus.hasPrimaryFocus) {
          setState(() {
            selectMode = true;
            selectedIds
              ..clear()
              ..addAll(notes.map((n) => n.id));
          });
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          selectAdjacentNote(1);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          selectAdjacentNote(-1);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter && selected != null) {
          editor.currentState?.focusFirstBlock();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.delete &&
            listFocus.hasPrimaryFocus) {
          if (selectedIds.isNotEmpty && view != SystemFolders.deleted) {
            lib.bulkTrash(multiItems);
            if (selected != null && selectedIds.contains(selected!.id)) {
              selected = null;
            }
            clearMultiSelection();
            return KeyEventResult.handled;
          }
          if (selected != null && selected!.deleted == null) {
            lib.trash(selected!);
            setState(() => selected = null);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Stack(fit: StackFit.expand, children: [
        Container(
          decoration: BoxDecoration(
            color: phone ? cs.surface : cs.surfaceContainerLow,
        ),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (independentColumn) _searchField(),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
            child: Row(
              children: [
                if (parentFolder != null)
                  IconButton(
                    key: const ValueKey('parent-folder-back'),
                    tooltip: parentFolder.name,
                    onPressed: () {
                      AppMotion.hapticSelection();
                      choose(parentFolder.id);
                    },
                    icon: const Icon(Icons.arrow_back_rounded, size: 22),
                  )
                else if (!independentColumn)
                  IconButton(
                    key: const ValueKey('back-to-folders'),
                    tooltip: lib.t('Folders', 'Папки'),
                    onPressed: () {
                      searchFocus.unfocus();
                      setState(() {
                        if (!phone) _libraryCollapsed = false;
                        if (!phone && !lib.showFolders) {
                          guard(() => lib.preference('showFolders', 'true'));
                        }
                        mobilePage = 0;
                      });
                    },
                    icon: const Icon(Icons.arrow_back_rounded, size: 22),
                  )
                else const SizedBox(width: 9),
                Expanded(child: _editingFolderHeading
                ? Focus(
                    onKeyEvent: (_, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.escape) {
                        _commitFolderHeadingRename(cancel: true);
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: TextField(
                      key: const ValueKey('folder-heading-input'),
                      controller: _folderHeadingCtrl,
                      focusNode: _folderHeadingFocus,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _commitFolderHeadingRename(),
                      style: TextStyle(
                        fontSize: phone ? 20 : 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.6,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: AppRadii.brMd,
                        ),
                      ),
                    ),
                  )
                : GestureDetector(
                    key: const ValueKey('folder-heading-title'),
                    onDoubleTap: _editableCurrentFolder != null
                        ? _startEditingFolderHeading
                        : null,
                    child: Tooltip(
                      message: _editableCurrentFolder != null
                          ? lib.t(
                              'Double-click to rename folder',
                              'Нажмите дважды, чтобы переименовать папку',
                            )
                          : '',
                      child: Text(
                        view == SystemFolders.all && !phone ? lib.t('Notes', 'Заметки') : heading,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: phone ? 21 : 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -.3,
                        ),
                      ),
                    ),
                  ),
                ),
                if (independentColumn)
                  _voiceComposeGesture('desktop-header', IconButton(
                    key: const ValueKey('notes-compose'),
                    tooltip: _workspaceVoiceBackend.supported ? null : lib.t('New note', 'Новая заметка'),
                    onPressed: _voiceButtonTap,
                    icon: _voiceComposeGlyph(context, 21),
                  )),
                if (phone && lib.hasActiveSyncConfig)
                  _SyncStatusDot(
                    key: const ValueKey('sync-status-dot-list'),
                    lib: lib,
                    compact: false,
                    onTap: () {
                      AppMotion.hapticSelection();
                      lib.syncSilent();
                    },
                    onLongPress: settings,
                  ),
                AnimatedSwitcher(
                  duration: AppMotion.duration(context, AppMotion.normal),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.84, end: 1.0).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: AppMotion.iosCurve,
                        ),
                      ),
                      child: child,
                    ),
                  ),
                  child: (phone && (selectMode || selectedIds.isNotEmpty))
                      ? AnimatedPressScale(
                          key: const ValueKey('list-select-done-pill'),
                          haptic: true,
                          onTap: clearMultiSelection,
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: cs.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.check_rounded,
                              size: 20,
                              color: cs.onPrimary,
                            ),
                          ),
                        )
                      : IconButton(
                          key: const ValueKey('list-more-menu'),
                          tooltip: lib.t('Grouping', 'Группировка'),
                          onPressed: _openNoteGrouping,
                          icon: Icon(_noteGroupingIcon, color: cs.onSurface, size: 21),
                        ),
                ),
              ],
            ),
          ),
          if (!independentColumn)
            _searchField(),
          const SizedBox(height: 5),
          if (view == SystemFolders.deleted)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 12, 4),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    lib.t(
                      'Notes are kept here for 30 days.',
                      'Заметки хранятся здесь 30 дней.',
                    ),
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('trash-delete-all'),
                    style: TextButton.styleFrom(
                      foregroundColor: cs.error,
                      minimumSize: Size(0, PanelSpacing.target(context)),
                    ),
                    onPressed: _emptyingTrash ||
                            lib.countForView(SystemFolders.deleted) == 0
                        ? null
                        : _deleteAllTrash,
                    child: Text(lib.t('Delete All', 'Удалить всё')),
                  ),
                ],
              ),
            ),
          Expanded(
            child: notes.isEmpty && !hasSubfolders
                ? Center(
                    child: Text(
                      lib.t(
                        query.isEmpty ? 'No Notes' : 'No Results',
                        query.isEmpty ? 'Нет заметок' : 'Ничего не найдено',
                      ),
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    physics: AppMotion.scrollPhysics(context),
                    primary: false,
                    padding: EdgeInsets.fromLTRB(12, 0, 12, phone ? 96 : 12),
                    itemCount: notes.length + (hasSubfolders ? 1 : 0),
                    itemBuilder: (context, rawIndex) {
                      if (hasSubfolders && rawIndex == 0) {
                        return Padding(
                          key: const ValueKey('subfolders-section'),
                          padding: const EdgeInsets.only(bottom: 18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(2, 0, 0, 10),
                                child: Text(
                                  lib.t('Folders', 'Папки'),
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Container(
                                decoration: BoxDecoration(
                                  color: phone
                                      ? cs.surface
                                      : cs.surfaceContainerLow,
                                  borderRadius: AppRadii.brLg,
                                  border: Border.all(
                                    color: cs.outlineVariant.withValues(
                                      alpha: .4,
                                    ),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (int i = 0; i < subFolders.length; i++)
                                      () {
                                        final sf = subFolders[i];
                                        final sfCount = lib.countForView(sf.id);
                                        return Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            key: ValueKey('subfolder-${sf.id}'),
                                            onTap: () {
                                              AppMotion.hapticSelection();
                                              choose(sf.id);
                                            },
                                            onLongPress: () {
                                              AppMotion.hapticImpact();
                                              _showFolderBottomSheet(sf);
                                            },
                                            child: Container(
                                              padding: EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: phone ? 14 : 11,
                                              ),
                                              decoration: i <
                                                      subFolders.length - 1
                                                  ? BoxDecoration(
                                                      border: Border(
                                                        bottom: BorderSide(
                                                          color: cs
                                                              .outlineVariant
                                                              .withValues(
                                                                alpha: .4,
                                                              ),
                                                          width: .5,
                                                        ),
                                                      ),
                                                    )
                                                  : null,
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    sf.rule != null
                                                        ? AppIcons.smartFolder
                                                        : AppIcons.folder,
                                                    size: phone ? 22 : 19,
                                                    color: cs.primary,
                                                  ),
                                                  const SizedBox(width: 12),
                                                  Expanded(
                                                    child: Text(
                                                      sf.name,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize:
                                                            phone ? 17 : 15,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                    ),
                                                  ),
                                                  Text(
                                                    '$sfCount',
                                                    style: TextStyle(
                                                      fontSize: phone ? 16 : 13,
                                                      color:
                                                          cs.onSurfaceVariant,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Icon(
                                                    AppIcons.forward,
                                                    size: 19,
                                                    color: cs.outlineVariant,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      }(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      final index = hasSubfolders ? rawIndex - 1 : rawIndex;
                      final n = notes[index];
                      final swipeSelected = selectedIds.contains(n.id);
                      final group = noteGroupLabel(n, groupMode);
                      final groupKey = noteGroupKey(n,groupMode);
                      final showGroupHeaders = groupMode != 'none';
                      final start =
                          index == 0 ||
                          (showGroupHeaders &&
                              noteGroupKey(notes[index - 1], groupMode) !=
                                  groupKey);
                      final end =
                          index == notes.length - 1 ||
                          (showGroupHeaders &&
                              noteGroupKey(notes[index + 1], groupMode) !=
                                  groupKey);
                      final grouped = showGroupHeaders && group.isNotEmpty;
                      final paneBackground = phone ? cs.surface : cs.surfaceContainerLow;
                      // One continuous rounded card for each existing contiguous
                      // group, rendered in lazy segments rather than eagerly
                      // building every note in the group.
                      final groupBackground = grouped
                          ? Color.alphaBlend((cs.brightness == Brightness.dark
                              ? Colors.black.withValues(alpha: .16)
                              : cs.onSurface.withValues(alpha: .045)), paneBackground)
                          : paneBackground;
                      return Padding(
                        padding: EdgeInsets.only(top: grouped && start && index > 0 ? 8 : 0),
                        child: ClipRRect(
                          key: grouped ? ValueKey('note-group-segment-${n.id}') : null,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(start ? AppRadii.lg : 0),
                            bottom: Radius.circular(end ? AppRadii.lg : 0),
                          ),
                          child: ColoredBox(
                            key: grouped ? ValueKey('note-group-surface-${n.id}') : null,
                            color: groupBackground,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (grouped && start)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 14, 3),
                                    child: Semantics(header: true, child: Text(
                                      group,
                                      key: ValueKey('note-group-header-${n.id}'),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
                                          color: cs.onSurface),
                                    )),
                                  ),
                          LongPressDraggable<_NoteDrag>(
                              data: _NoteDrag(
                                selectedIds.contains(n.id)
                                    ? selectedIds.toList()
                                    : [n.id],
                              ),
                              delay: const Duration(milliseconds: 650),
                              feedback: Material(
                                elevation: 8,
                                borderRadius: BorderRadius.circular(14),
                                child: SizedBox(
                                  width: 240,
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Text(
                                      selectedIds.contains(n.id) &&
                                              selectedIds.length > 1
                                          ? lib.noteCount(selectedIds.length)
                                          : n.locked
                                          ? lib.t(
                                              'Protected note',
                                              'Защищённая заметка',
                                            )
                                          : n.effectiveTitle.isEmpty
                                          ? lib.t('New Note', 'Новая заметка')
                                          : n.effectiveTitle,
                                    ),
                                  ),
                                ),
                              ),
                              child: SwipeableNoteTile(
                                key: ValueKey('swipe-${n.id}'),
                                noteId: n.id,
                                enabled: n.deleted == null,
                                isPinned: n.pinned,
                                showShare: !swipeSelected,
                                pinLabel: lib.t(
                                  swipeSelected
                                      ? (multiItems.every((item) => item.pinned)
                                            ? 'Unpin selected'
                                            : 'Pin selected')
                                      : (n.pinned ? 'Unpin' : 'Pin'),
                                  swipeSelected
                                      ? (multiItems.every((item) => item.pinned)
                                            ? 'Открепить выбранные'
                                            : 'Закрепить выбранные')
                                      : (n.pinned ? 'Открепить' : 'Закрепить'),
                                ),
                                moveLabel: lib.t('Move', 'Папка'),
                                shareLabel: lib.t('Share', 'Отправить'),
                                deleteLabel: lib.t('Delete', 'Удалить'),
                                activeOpenId: _openSwipeNoteId,
                                backgroundColor: grouped ? groupBackground : null,
                                onPin: () {
                                  if (selectedIds.contains(n.id)) {
                                    final items = _multiSelectedNotes;
                                    lib.bulkPin(
                                      items,
                                      !items.every((item) => item.pinned),
                                    );
                                    clearMultiSelection();
                                  } else {
                                    n.pinned = !n.pinned;
                                    lib.changed(n);
                                  }
                                },
                                onMove: () async {
                                  if (!selectedIds.contains(n.id)) {
                                    await move(n);
                                    return;
                                  }
                                  final items = _multiSelectedNotes;
                                  final dest = await pickDestinationFolder(
                                    lib.t(
                                      'Move selected notes',
                                      'Переместить выбранные заметки',
                                    ),
                                  );
                                  if (dest != null && mounted) {
                                    lib.bulkMove(items, dest);
                                    clearMultiSelection();
                                  }
                                },
                                onShare: () => showExportNoteDialog(n, share: true),
                                onDelete: () {
                                  if (selectedIds.contains(n.id)) {
                                    final items = _multiSelectedNotes;
                                    lib.bulkTrash(items);
                                    if (selected != null &&
                                        selectedIds.contains(selected!.id)) {
                                      selected = null;
                                    }
                                    clearMultiSelection();
                                  } else {
                                    lib.trash(n);
                                    setState(() {
                                      if (selected?.id == n.id) selected = null;
                                    });
                                    _showMovedToTrashSnackBar(n);
                                  }
                                },
                                child: noteCard(n, notes, groupBackground: grouped ? groupBackground : null),
                              ),
                            ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (selectedIds.isNotEmpty || selectMode ||
              (!phone && MediaQuery.sizeOf(context).width < _wideBreakpoint))
          Container(
            height: 56,
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow.withValues(alpha: .95),
              border: Border(
                top: BorderSide(color: cs.outlineVariant.withValues(alpha: .5)),
              ),
            ),
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.normal),
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.18),
                    end: Offset.zero,
                  ).animate(
                    CurvedAnimation(
                      parent: animation,
                      curve: AppMotion.iosCurve,
                    ),
                  ),
                  child: child,
                ),
              ),
              child: selectedIds.isNotEmpty || selectMode
                ? Row(
                    key: const ValueKey('bulk-action-bar'),
                    children: [
                      const SizedBox(width: 8),
                      Text(
                        '${selectedIds.length}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                      IconButton(
                        tooltip: lib.t('Select all', 'Выбрать все'),
                        onPressed: () => setState(() {
                          selectedIds
                            ..clear()
                            ..addAll(notes.map((n) => n.id));
                        }),
                        icon: const Icon(Icons.select_all, size: 18),
                      ),
                      if (selectedIds.isEmpty)
                        const Spacer()
                      else if (view == SystemFolders.deleted) ...[
                        IconButton(
                          tooltip: lib.t('Restore selected', 'Восстановить'),
                          onPressed: () {
                            lib.bulkRestore(multiItems);
                            clearMultiSelection();
                          },
                          icon: const Icon(Icons.restore, size: 19),
                        ),
                        IconButton(
                          tooltip: lib.t(
                            'Delete permanently',
                            'Удалить навсегда',
                          ),
                          onPressed: () => guard(() async {
                            if (await confirm(
                              lib.t('Delete forever?', 'Удалить навсегда?'),
                              lib.t(
                                'Selected notes cannot be recovered.'+
                                  (lib.googleDriveHasHistory?' Existing Google Drive revision history is not erased.':''),
                                'Выбранные заметки нельзя будет восстановить.'+
                                  (lib.googleDriveHasHistory?' Ранее загруженная история Google Диска не стирается.':''),
                              ),
                            )) {
                              await lib.bulkPurge(multiItems);
                              if (selected != null &&
                                  selectedIds.contains(selected!.id)) {
                                selected = null;
                              }
                              clearMultiSelection();
                            }
                          }),
                          icon: const Icon(
                            Icons.delete_forever_outlined,
                            size: 19,
                          ),
                        ),
                      ] else ...[
                        IconButton(
                          tooltip: lib.t(
                            multiItems.every((n) => n.pinned)
                                ? 'Unpin selected'
                                : 'Pin selected',
                            multiItems.every((n) => n.pinned)
                                ? 'Открепить выбранные'
                                : 'Закрепить выбранные',
                          ),
                          onPressed: () {
                            final allPinned = multiItems.every((n) => n.pinned);
                            lib.bulkPin(multiItems, !allPinned);
                            clearMultiSelection();
                          },
                          icon: const Icon(Icons.push_pin_outlined, size: 18),
                        ),
                        IconButton(
                          tooltip: lib.t('Move selected', 'Переместить'),
                          onPressed: () async {
                            final dest = await pickDestinationFolder(
                              lib.t(
                                'Move selected notes',
                                'Переместить выбранные заметки',
                              ),
                            );
                            if (dest != null) {
                              lib.bulkMove(multiItems, dest);
                              clearMultiSelection();
                            }
                          },
                          icon: const Icon(
                            Icons.drive_file_move_outline,
                            size: 19,
                          ),
                        ),
                        IconButton(
                          tooltip: lib.t('Copy selected', 'Скопировать'),
                          onPressed: () async {
                            final dest = await pickDestinationFolder(
                              lib.t(
                                'Copy selected notes',
                                'Скопировать выбранные заметки',
                              ),
                            );
                            if (dest != null) {
                              lib.bulkCopy(multiItems, dest);
                              clearMultiSelection();
                            }
                          },
                          icon: const Icon(Icons.copy_outlined, size: 18),
                        ),
                        IconButton(
                          tooltip: lib.t('Delete selected', 'Удалить'),
                          onPressed: () {
                            lib.bulkTrash(multiItems);
                            if (selected != null &&
                                selectedIds.contains(selected!.id)) {
                              selected = null;
                            }
                            clearMultiSelection();
                          },
                          icon: const Icon(Icons.delete_outline, size: 19),
                        ),
                      ],
                      IconButton(
                        tooltip: lib.t('Cancel', 'Отмена'),
                        onPressed: clearMultiSelection,
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  )
                : Row(
                    key: const ValueKey('list-count-bar'),
                    children: [
                      const SizedBox(width: 48),
                      Expanded(
                        child: Text(
                          lib.noteCount(notes.length),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      if (view == SystemFolders.deleted)
                        const SizedBox(width: 48)
                      else ...[
                        AnimatedPressScale(
                          haptic: true,
                          child: IconButton(
                            tooltip: lib.t('New note', 'Новая заметка'),
                            onPressed: newNote,
                            icon: FolioIcon(
                              FolioGlyph.compose,
                              size: 22,
                              color: cs.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
            ),
          ),
        ],
      ),
        ),
        // A dimmed list confirms native capture, not just a permission request.
        // This barrier is below the existing FAB and the global controls, so
        // it cannot steal the original pointer or prevent lock/stop/cancel.
        Positioned.fill(child: ListenableBuilder(
          listenable: _workspaceVoice,
          builder: (context, _) {
            final recording = _voiceAllowed &&
                (_workspaceVoice.phase == VoiceCapturePhase.recording ||
                 _workspaceVoice.phase == VoiceCapturePhase.locked);
            return IgnorePointer(
              // Desktop compose lives inside the list header; don't block its
              // locked stop button. Phone FAB is above the visual barrier.
              ignoring: !recording || !phone,
              child: AnimatedOpacity(
                key: const ValueKey('voice-recording-scrim'),
                opacity: recording ? 1 : 0,
                duration: AppMotion.duration(context, AppMotion.fast),
                child: ColoredBox(color: Colors.black.withValues(alpha: voiceCaptureScrimOpacity)),
              ),
            );
          },
        )),
        if (phone && !selectMode && selectedIds.isEmpty && view != SystemFolders.deleted)
          Positioned(
            right: 20, bottom: 20,
            child: _voiceComposeGesture('mobile', FloatingActionButton(
              key: const ValueKey('focus-compose-mobile'), heroTag: null,
              tooltip: _workspaceVoiceBackend.supported ? null : lib.t('New note', 'Новая заметка'),
              onPressed: _voiceButtonTap, elevation: 3,
              foregroundColor: cs.onPrimary, backgroundColor: cs.primary,
              shape: RoundedRectangleBorder(borderRadius: AppRadii.brLg),
              child: _voiceComposeGlyph(context, 25),
            )),
          ),
      ]),
    );
  }

  Widget noteCard(Note n, List<Note> currentList, {Color? groupBackground}) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    // Legacy compactNoteList settings remain readable for older builds,
    // but the current UI consistently uses the compact note layout.
    const thumbnailSize = 40.0;
    final grouped = groupBackground != null;
    // Android's notes screen is denser while the three lines remain at the
    // user's original text scale. Keep the 48dp hit target and group spacing.
    final mobileDense = phone && Theme.of(context).platform == TargetPlatform.android;
    final padY = mobileDense
        ? (grouped ? 1.5 : 2.0)
        : grouped ? (phone ? 6.0 : 4.0) : (phone ? 7.0 : 5.0);
    final gap = mobileDense ? .5 : 1.0;
    final rowBackground = groupBackground ?? (phone ? cs.surface : cs.surfaceContainerLow);
    final date = DateTime.fromMillisecondsSinceEpoch(n.updated);
    final displayTitle = n.effectiveTitle;
    final resultQuery = n.locked || n.deleted != null || n.purged
        ? null : SearchQuery(query);
    final preview = n.locked ? '' : (resultQuery?.snippet(
        displayTitle, n.cardPreview, () => n.previewText) ?? n.cardPreview);
    final isMultiSelected = selectedIds.contains(n.id);
    final paintedBackground = isMultiSelected || selected?.id == n.id
        ? Color.alphaBlend(cs.primary.withValues(alpha:isMultiSelected ? .26 : .18),
            rowBackground)
        : rowBackground;
    final mutedPreview=FolioTheme.notePreviewColor(cs.onSurfaceVariant,paintedBackground);
    final image = n.listImage;
    ImageProvider? thumbnail;
    if (image != null) {
      final relPath = image['relPath'];
      if (relPath is String) {
        try {
          thumbnail = FileImage(lib.attachments.fileFor(relPath));
        } on FormatException {
          // A malformed path is not a local thumbnail.
        }
      }
      final data = image['data'];
      if (thumbnail == null && data is String && data.isNotEmpty) {
        thumbnail = ImageByteCache.providerFor(data, idHint:
          (image['sha256'] ?? image['attachmentId'] ?? image['id'])?.toString());
      }
    }
    final thumbnailPixels = (thumbnailSize * MediaQuery.devicePixelRatioOf(context))
        .ceil().clamp(40, 216).toInt();
    final card = GestureDetector(
      onSecondaryTapDown: Platform.isWindows
          ? (_) => _toggleNoteMultiSelection(n)
          : null,
      child: AnimatedContainer(
        duration: AppMotion.duration(context, AppMotion.fast),
        curve: AppMotion.enterCurve,
        decoration: BoxDecoration(
          borderRadius: AppRadii.brSm,
          color: paintedBackground,
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _handleNoteTap(n, currentList, phone: phone),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: EdgeInsets.fromLTRB(14, padY, 14, padY),
              child: Row(
                children: [
                  AnimatedSize(
                    duration: AppMotion.duration(context, AppMotion.fast),
                    curve: AppMotion.iosCurve,
                    alignment: Alignment.centerLeft,
                    child: (selectMode || selectedIds.isNotEmpty)
                        ? Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: AnimatedSwitcher(
                              duration: AppMotion.duration(
                                context,
                                AppMotion.fast,
                              ),
                              child: Icon(
                                key: ValueKey(isMultiSelected),
                                isMultiSelected
                                    ? AppIcons.checkCircle
                                    : AppIcons.uncheckedCircle,
                                size: 20,
                                color: isMultiSelected
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (n.pinned) ...[
                              Icon(AppIcons.pinned, size: 13, color: cs.primary),
                              const SizedBox(width: 4),
                            ],
                            if (n.locked) ...[
                              const Icon(AppIcons.lock, size: 14),
                              const SizedBox(width: 4),
                            ],
                          Expanded(
                            child: searchHighlightedText(context,
                              n.locked
                                  ? lib.t(
                                      'Protected note',
                                      'Защищённая заметка',
                                    )
                                  : displayTitle.isEmpty
                                  ? lib.t('New Note', 'Новая заметка')
                                  : displayTitle,
                              displayTitle.isEmpty ? null : resultQuery,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                 fontSize: phone ? 17 : 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                       SizedBox(height: gap),
                      searchHighlightedText(context,
                        n.locked
                            ? lib.t('Locked', 'Заблокировано')
                            : preview.isEmpty
                            ? lib.t('No additional text', 'Нет дополнительного текста')
                            : preview,
                        preview.isEmpty ? null : resultQuery,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: phone ? 14 : 12,
                          color: mutedPreview,
                        ),
                      ),
                       SizedBox(height: gap),
                      Row(children: [
                        Flexible(child: Text(
                          MaterialLocalizations.of(context).formatMediumDate(date),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: phone ? 13 : 12, color: cs.onSurfaceVariant))),
                        if ((view == SystemFolders.all || view == SystemFolders.recent ||
                            view == SystemFolders.pinned) && n.folder != SystemFolders.notes) ...[
                          const SizedBox(width: 8),
                          Icon(Icons.folder_outlined, size: 13, color: cs.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Flexible(child: Text(folderDisplayName(n.folder),
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                        ],
                      ]),
                    ],
                  ),
                ),
                if (thumbnail != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: ClipRRect(
                      borderRadius: AppRadii.brSm,
                      child: Image(
                        image: ResizeImage(thumbnail, width: thumbnailPixels,
                            height: thumbnailPixels, policy: ResizeImagePolicy.fit),
                        gaplessPlayback: true,
                          width: thumbnailSize,
                          height: thumbnailSize,
                        fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                            const Icon(Icons.insert_drive_file_outlined),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
    return GestureDetector(
      supportedDevices: const {ui.PointerDeviceKind.touch},
      onLongPress: () => _toggleNoteMultiSelection(n),
      child: card,
    );
  }

  Widget detail({bool inspectorVisible = false, bool concentrating = false}) {
    final n = selected;
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < _phoneBreakpoint;
    final showMobileDone =
        phone &&
        n != null &&
        n.deleted == null &&
        MediaQuery.viewInsetsOf(context).bottom > 40;
    if (n == null) return ColoredBox(color: cs.surface, child: welcome());
    return ColoredBox(
      color: cs.surface,
      child: Column(
      children: [
         if (!concentrating)
        Container(
          height: n.deleted == null ? 55 : (phone ? 48 : 44),
          padding: EdgeInsets.symmetric(horizontal: phone ? 12 : 20),
          color: cs.surface,
          child: Row(
            children: [
              if (phone)
                IconButton(
                  tooltip: _canReturnFromBacklink ? lib.t('Back', 'Назад') : lib.t('Notes', 'Заметки'),
                  onPressed: () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    if (_returnFromBacklink()) return;
                    setState(() {
                      _quickNoteBanner = false;
                      mobilePage = 1;
                    });
                  },
                  icon: const Icon(AppIcons.back),
                ),
              if (_quickNoteBanner) ...[
                Flexible(child: Text(
                  lib.t('Quick Note', 'Быстрая заметка'),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                IconButton(
                  tooltip: lib.t('New', 'Новая'),
                  onPressed: () => _openAndroidQuickNote(forceNew: true),
                  icon: const Icon(Icons.add),
                ),
              ] else if (!phone)
                Expanded(child: Align(alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const ValueKey('focus-folder-button'),
                    onPressed: n.deleted == null ? () => guard(() => move(n)) : null,
                    style: TextButton.styleFrom(foregroundColor: cs.onSurface,
                        padding: const EdgeInsets.symmetric(horizontal: 6)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(n.locked ? AppIcons.lock : Icons.folder_outlined, size: 19),
                      const SizedBox(width: 7),
                      Flexible(child: Text(folderDisplayName(n.folder),
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                      if (n.deleted == null) const Icon(Icons.keyboard_arrow_down, size: 16),
                    ]),
                  ),
                )),
              if (n.pinned && n.deleted == null) ...[
                const SizedBox(width: 8),
                Icon(AppIcons.pinned, size: 15, color: cs.primary),
              ],
              if (phone || _quickNoteBanner) const Spacer(),
              if (_canInspect(n))
                IconButton(
                  key: const ValueKey('focus-export'),
                  tooltip: lib.t('Export', 'Экспорт'),
                  onPressed: () => guard(() => showExportNoteDialog(n)),
                  icon: const Icon(AppIcons.export, size: 20),
                ),
              if (n.deleted != null) ...[
                IconButton(
                  key: const ValueKey('trash-note-restore'),
                  tooltip: lib.t('Restore', 'Восстановить'),
                  constraints: BoxConstraints.tightFor(
                    width: PanelSpacing.target(context),
                    height: PanelSpacing.target(context),
                  ),
                  onPressed: () {
                    lib.restore(n);
                    choose('all');
                  },
                  icon: const Icon(AppIcons.restore, size: 19),
                ),
                IconButton(
                  key: const ValueKey('trash-note-purge'),
                  constraints: BoxConstraints.tightFor(
                    width: PanelSpacing.target(context),
                    height: PanelSpacing.target(context),
                  ),
                  tooltip: lib.t('Delete permanently', 'Удалить навсегда'),
                  onPressed: () => guard(() async {
                    if (await confirm(
                      lib.t('Delete forever?', 'Удалить навсегда?'),
                      lib.t(
                        'This note cannot be recovered.'+
                          (lib.googleDriveHasHistory?' Existing Google Drive revision history is not erased.':''),
                        'Эту заметку нельзя будет восстановить.'+
                          (lib.googleDriveHasHistory?' Ранее загруженная история Google Диска не стирается.':''),
                      ),
                    )) {
                      await lib.purge(n);
                      setState(() => selected = null);
                    }
                  }),
                  icon: const Icon(AppIcons.trashForever, size: 20),
                ),
              ] else ...[
                PopupMenuButton<String>(
                  key: const ValueKey('note-more-menu'),
                  tooltip: lib.t('More actions', 'Ещё'),
                  icon: const Icon(AppIcons.more, size: 20),
                  onSelected: (v) => guard(() async {
                    switch (v) {
                      case 'structure':
                        await _showStructure(n);
                      case 'pin':
                        n.pinned = !n.pinned;
                        lib.changed(n);
                      case 'move':
                        await move(n);
                      case 'new_window':
                        await openInNewWindow(n);
                      case 'protect':
                        await toggleProtection(n);
                      case 'unprotect':
                        await lib.unprotect(n);
                      case 'duplicate':
                        duplicateNote(n);
                       case 'collaborate':
                         await _manageCollaboration(n);
                      case 'delete':
                        lib.trash(n);
                        setState(() => selected = null);
                        _showMovedToTrashSnackBar(n);
                    }
                  }),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'pin',
                      child: Row(
                        children: [
                          Icon(
                            AppIcons.pinned,
                            size: 18,
                            color: n.pinned ? cs.primary : cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Flexible(child: Text(
                            lib.t(
                              n.pinned ? 'Unpin' : 'Pin note',
                              n.pinned ? 'Открепить' : 'Закрепить',
                            ),
                          )),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'move',
                      child: Row(
                        children: [
                          const Icon(AppIcons.move, size: 18),
                          const SizedBox(width: 10),
                          Flexible(child: Text(lib.t('Move to folder', 'Переместить в папку'))),
                        ],
                      ),
                    ),
                    if (Platform.isWindows)
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'new_window',
                        child: Row(
                          children: [
                            const FolioIcon(FolioGlyph.popout, size: 17),
                            const SizedBox(width: 10),
                            Flexible(child: Text(
                              lib.t(
                                'Open in new window',
                                'Открыть в новом окне',
                              ),
                            )),
                          ],
                        ),
                      ),
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'protect',
                      child: Row(
                        children: [
                          Icon(
                            n.locked ? AppIcons.lock : AppIcons.unlock,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          Flexible(child: Text(
                            lib.t(
                              n.locked ? 'Lock now' : 'Protect note',
                              n.locked ? 'Заблокировать' : 'Защитить заметку',
                            ),
                          )),
                        ],
                      ),
                    ),
                    if (n.locked)
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'unprotect',
                        child: Row(
                          children: [
                            const Icon(AppIcons.unlock, size: 18),
                            const SizedBox(width: 10),
                            Flexible(child: Text(lib.t('Remove protection', 'Снять защиту'))),
                          ],
                        ),
                      ),
                    if (!n.locked) ...[
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'structure',
                        child: Row(children: [
                          const Icon(Icons.toc_rounded, size: 20), const SizedBox(width: 10),
                          Flexible(child: Text(lib.t('Outline and tags', 'Структура и теги'))),
                        ]),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'collaborate',
                        child: Row(
                          children: [
                            Icon(
                              Icons.group_outlined,
                              size: 18,
                              color: _collaboration.issueFor(n) != null
                                  ? cs.error
                                  : null,
                            ),
                            const SizedBox(width: 10),
                            Flexible(child: Text(_collaboration.linkFor(n) == null
                                ? lib.t('Edit together…', 'Редактировать вместе…')
                                : lib.t('Manage shared note…', 'Управление общим доступом…'))),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        height: PanelSpacing.target(context),
                        value: 'duplicate',
                        child: Row(
                          children: [
                            const Icon(AppIcons.duplicate, size: 18),
                            const SizedBox(width: 10),
                            Flexible(child: Text(lib.t('Duplicate', 'Дублировать'))),
                          ],
                        ),
                      ),
                    ],
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      height: PanelSpacing.target(context),
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(AppIcons.trash, size: 18, color: cs.error),
                          const SizedBox(width: 10),
                          Flexible(child: Text(
                            lib.t('Move to Recently Deleted', 'Удалить'),
                            style: TextStyle(color: cs.error),
                          )),
                        ],
                      ),
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: AppMotion.duration(context, AppMotion.normal),
                  curve: AppMotion.iosCurve,
                  alignment: Alignment.centerRight,
                  child: showMobileDone
                      ? Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: AnimatedPressScale(
                            key: const ValueKey('editor-done-pill'),
                            haptic: true,
                            onTap: () {
                              FocusManager.instance.primaryFocus?.unfocus();
                            },
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: cs.primary,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                size: 20,
                                color: cs.onPrimary,
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: n.locked && !lib.unlocked.contains(n.id)
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 44,
                        color: cs.primary,
                      ),
                      const SizedBox(height: 22),
                      Text(
                        lib.t('A private thought.', 'Личная мысль.'),
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        lib.t(
                          'Unlock with your device to read this note.',
                          'Подтвердите личность, чтобы прочитать заметку.',
                        ),
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: () => guard(() => lib.unlock(n)),
                        icon: const Icon(Icons.fingerprint),
                        label: Text(lib.t('Unlock note', 'Открыть заметку')),
                      ),
                    ],
                  ),
                )
              : AbsorbPointer(
                  absorbing: n.deleted != null,
                  child: NoteEditor(
                    key: _keyForEditor(n),
                    canReceiveFileDrop: () => mounted && identical(selected, n) &&
                        (MediaQuery.sizeOf(context).width >= _phoneBreakpoint ||
                            mobilePage == 2),
                     showInlineTags: !inspectorVisible && !concentrating,
                     onActiveSectionChanged: (id) => _onActiveSectionChanged(n, id),
                    note: n,
                    lib: lib,
                    changed: () => lib.changed(n),
                    onNavigateToNote: (id, {sectionBlockId}) =>
                        navigateToNote(id, sectionBlockId: sectionBlockId),
                    highlightSectionBlockId: _highlightSectionId,
                    globalSearchQuery: !n.locked && n.deleted == null && !n.purged &&
                        query.trim().isNotEmpty && SearchQuery(query).matches(n.plain)
                        ? query : '',
                  ),
                ),
        ),
      ],
      ),
    );
  }

  Future<String?> pickDestinationFolder(String title) async {
    final options = <(String, String, int)>[];
    void addTree(String? parentId, int depth) {
      for (final f in lib.childFolders(parentId)) {
        if (f.rule != null) continue;
        options.add((
          f.id,
          f.id == 'notes'
              ? lib.t('All Notes (No folder)', 'Без папки (Все заметки)')
              : f.name,
          depth,
        ));
        addTree(f.id, depth + 1);
      }
    }

    addTree(null, 0);
    options.add((
      SystemFolders.quickNotes,
      lib.t('Quick Notes', 'Быстрые заметки'),
      0,
    ));

    if (AppMotion.useMobileMotion(context)) {
      return AppMotion.showStackedSheet<String>(
        context: context,
        maxHeightFactor: 0.72,
        builder: (ctx) {
          final cs = Theme.of(ctx).colorScheme;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
                child: Row(
                  children: [
                    AnimatedPressScale(
                      haptic: true,
                      onTap: () => Navigator.pop(ctx),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: cs.surface,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Icon(
                          AppIcons.close,
                          size: 18,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        title,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 36),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  physics: AppMotion.scrollPhysics(ctx, alwaysScrollable: false),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  child: Container(
                    decoration: BoxDecoration(
                      color: cs.surface,
                      borderRadius: AppRadii.brLg,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final item in options)
                          ListTile(
                            leading: Icon(
                              AppIcons.folder,
                              size: 20,
                              color: cs.primary,
                            ),
                            contentPadding: EdgeInsets.only(
                              left: 16 + item.$3 * 16.0,
                              right: 16,
                            ),
                            title: Text(item.$2),
                            onTap: () => Navigator.pop(ctx, item.$1),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    return AppMotion.showDialogAnimated<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final item in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, item.$1),
              child: Padding(
                padding: EdgeInsets.only(left: item.$3 * 16.0),
                child: Text(item.$2),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> move(Note n) async {
    final id = await pickDestinationFolder(
      lib.t('Move note', 'Переместить заметку'),
    );
    if (id != null) {
      n.folder = id;
      lib.changed(n);
      setState(() {});
    }
  }

  Widget welcome() => Center(
    child: Text(
      lib.t('No Note Selected', 'Заметка не выбрана'),
      style: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  String noteGroupKey(Note note,String groupMode) {
    if(groupMode=='folder') {
      if(note.pinned) return 'pinned';
      return 'folder:${noteGroupingFolder(note,lib.folders)?.id??''}';
    }
    return noteGroupLabel(note,groupMode);
  }

  String noteGroupLabel(Note note, String groupMode) {
    if(groupMode=='none') return '';
    final criterion=explicitGrouping(groupMode);
    if(note.pinned && (criterion!=null || view!=SystemFolders.recent)) {
      return lib.t('Pinned','Закреплённые');
    }
    if(groupMode=='tags' || criterion==NoteGroupingCriterion.tag) {
      final tag=primaryNoteTag(note);
      return tag.isEmpty?lib.t('Untagged','Без тегов'):tag;
    }
    if(criterion==NoteGroupingCriterion.title) {
      final initial=noteInitial(note);
      return initial.isEmpty?'#':initial;
    }
    if(criterion==NoteGroupingCriterion.folder) {
      final f=noteGroupingFolder(note,lib.folders);
      return f==null?lib.t('No folder','Без папки'):folderGroupingLabel(f,lib.folders);
    }
    return dateGroup(note,criterion:criterion);
  }

  Future<void> showExportNoteDialog(Note n, {bool share = false}) async {
    if (n.locked) {
      error(
        lib.t(
          'Unlock and remove protection before sharing or exporting.',
          'Снимите защиту с заметки перед отправкой или экспортом.',
        ),
      );
      return;
    }
    final dialogTitle = lib.t('Export note', 'Экспорт заметки');
    Widget buildExportOptions(BuildContext ctx) {
      final cs = Theme.of(ctx).colorScheme;
      Widget option(
        NoteExportFormat fmt,
        IconData icon,
        String title,
        String subtitle, {String? actionKey}
      ) => ListTile(
        minTileHeight: PanelSpacing.target(ctx),
        visualDensity: PanelSpacing.touch(ctx) ? VisualDensity.standard : VisualDensity.compact,
        key: ValueKey(actionKey ?? 'export-fmt-${fmt.name}'),
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: .12),
            borderRadius: AppRadii.brSm,
          ),
          child: Icon(icon, size: 20, color: cs.primary),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          subtitle,
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        onTap: () => Navigator.pop(ctx, fmt),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(
            NoteExportFormat.markdown,
            Icons.code_rounded,
            'Markdown (.md)',
            lib.t('Headings, lists, tables, links', 'Заголовки, списки, таблицы, ссылки'),
          ),
          option(
            NoteExportFormat.text,
            Icons.notes_rounded,
            lib.t('Plain text (.txt)', 'Текст (.txt)'),
            lib.t('Clean universal text format', 'Чистый универсальный текст'),
          ),
          option(
            NoteExportFormat.html,
            Icons.html_rounded,
            'HTML (.html)',
            lib.t('Standalone note with formatting and images', 'Отдельная заметка с оформлением и картинками'),
          ),
          option(
            NoteExportFormat.pdf,
            Icons.picture_as_pdf_rounded,
            'PDF (.pdf)',
            lib.t('A4 with selectable text and clickable links', 'A4 с выделяемым текстом и активными ссылками'),
          ),
          const Divider(height: 8),
          option(
            NoteExportFormat.clipboard,
            AppIcons.share,
            lib.t('Send a copy', 'Отправить копию'),
            lib.t('To clipboard', 'В буфер обмена'),
            actionKey:'export-send-copy',
          ),
        ],
      );
    }

    final NoteExportFormat? format = share
        ? NoteExportFormat.clipboard
        : AppMotion.useMobileMotion(context)
        ? await AppMotion.showStackedSheet<NoteExportFormat>(
            context: context,
            maxHeightFactor: 0.78,
            builder: (ctx) {
              final cs = Theme.of(ctx).colorScheme;
              return SingleChildScrollView(
                key: const ValueKey('export-note-dialog'),
                physics: AppMotion.scrollPhysics(ctx, alwaysScrollable: false),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, PanelSpacing.bottom),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        AnimatedPressScale(
                          haptic: true,
                          onTap: () => Navigator.pop(ctx),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: cs.surface,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: cs.outlineVariant.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Icon(
                              AppIcons.close,
                              size: 19,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                             dialogTitle,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 38),
                      ],
                    ),
                    const SizedBox(height: PanelSpacing.field),
                    Material(
                      color: cs.surface,
                      borderRadius: AppRadii.brLg,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: buildExportOptions(ctx),
                      ),
                    ),
                  ],
                ),
              );
            },
          )
        : await AppMotion.showDialogAnimated<NoteExportFormat>(
            context: context,
            builder: (ctx) => AlertDialog(
              key: const ValueKey('export-note-dialog'),
              titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              title: Row(
                children: [
                  Icon(AppIcons.export, size: 20),
                  const SizedBox(width: 10),
                  Expanded(child: Text(dialogTitle)),
                ],
              ),
              scrollable: true,
              content: SizedBox(width: 380, child: buildExportOptions(ctx)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(lib.t('Cancel', 'Отмена')),
                ),
              ],
            ),
          );
    if (format == null || !mounted || n.locked || n.purged || n.deleted != null) return;
    await guard(() async {
      await lib.flush();
      await lib.ensureNoteAttachmentsLoaded(
        n,
        requireBytes: format == NoteExportFormat.html || format == NoteExportFormat.pdf,
      );
      final stem = NoteExporter.safeFileStem(n);
      switch (format) {
        case NoteExportFormat.clipboard:
          await NoteExporter.copyToClipboard(n);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                duration: const Duration(seconds: 2),
                content: Text(
                  lib.t('Copied to clipboard', 'Скопировано в буфер обмена'),
                ),
              ),
            );
          }
        case NoteExportFormat.markdown:
          await Native.export(
            '$stem.md',
            base64Encode(utf8.encode(NoteExporter.toMarkdown(n))),
          );
        case NoteExportFormat.text:
          await Native.export(
            '$stem.txt',
            base64Encode(utf8.encode(NoteExporter.toPlainText(n))),
          );
        case NoteExportFormat.html:
          await Native.export(
            '$stem.html',
            base64Encode(utf8.encode(NoteExporter.toHtml(n))),
          );
        case NoteExportFormat.pdf:
          final pdfBytes = await NoteExporter.toPdfBytes(n);
          await Native.export('$stem.pdf', base64Encode(pdfBytes));
      }
    });
  }

  void _refreshSharedEditor(String? noteId) {
    if (!mounted) return;
    if (noteId == null || selected?.id != noteId) {
      setState(() {});
      return;
    }
    final previous = editor.currentState;
    final titleFocused = previous?.titleFocus.hasFocus ?? false;
    final titleSelection = previous?.title.selection;
    final blockId = previous?.activeId;
    final blockSelection =
        blockId != null && (previous?.focuses[blockId]?.hasFocus ?? false)
        ? previous?.active?.selection
        : null;
    setState(() {
      _editorIdentity = null;
    });
    if (!titleFocused && blockSelection == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final current = editor.currentState;
      if (!mounted || selected?.id != noteId || current == null) return;
      if (titleFocused) {
        current.focusTitle();
        if (titleSelection != null && titleSelection.isValid) {
          current.title.selection = TextSelection.collapsed(
            offset: titleSelection.extentOffset.clamp(
              0,
              current.title.text.length,
            ),
          );
        }
      } else if (blockId != null &&
          blockSelection != null &&
          blockSelection.isValid) {
        final controller = current.controllers[blockId];
        if (controller == null) return;
        controller.restoreSelectionPreservingPending(blockSelection);
        current.focus(blockId).requestFocus();
      }
    });
  }

  String _collaborationTooltip(Note note) => switch (_collaboration.issueFor(note)) {
    CollaborationIssue.offline => lib.t(
      'Collaboration · waiting for connection',
      'Общая заметка · ожидание связи',
    ),
    CollaborationIssue.unsupported => lib.t(
      'Collaboration · unsupported content',
      'Общая заметка · неподдерживаемое содержимое',
    ),
    _ => lib.t('Shared note', 'Общая заметка'),
  };

  void _showCollaborationIssue(String noteId, CollaborationIssue issue) {
    if (!mounted) return;
    setState(() {});
    if (selected?.id != noteId && issue != CollaborationIssue.conflictCopy) return;
    final message = switch (issue) {
      CollaborationIssue.offline => lib.t(
        'The collaboration server is unavailable. Your edits are saved here and will sync when it reconnects.',
        'Сервер совместной работы недоступен. Правки сохранены на устройстве и синхронизируются после подключения.',
      ),
      CollaborationIssue.unsupported => lib.t(
        'This shared note contains unsupported content. Remove it to resume syncing.',
        'В общей заметке есть неподдерживаемое содержимое. Удалите его, чтобы возобновить синхронизацию.',
      ),
      CollaborationIssue.conflictCopy => lib.t(
        'The same part was edited on two devices. Your version was saved as a separate note.',
        'Один фрагмент изменили на двух устройствах. Ваша версия сохранена отдельной заметкой.',
      ),
      CollaborationIssue.accessEnded => lib.t(
        'Sharing ended. A local copy remains on this device.',
        'Общий доступ закрыт. На устройстве осталась локальная копия.',
      ),
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _joinSharedNote({String initial = ''}) async {
    final input = await promptForCollaboration(
      context,
      lib,
      joining: true,
      initial: initial,
    );
    if (input == null || !mounted) return;
    final note = await _collaboration.join(CollaborationAddress.parse(input.$1));
    if (!mounted) return;
    choose(SystemFolders.all);
    navigateToNote(note.id);
  }

  Future<void> _manageCollaboration(Note note) async {
    var link = _collaboration.linkFor(note);
    if (link == null) {
      try {
        validateCollaborationContent(note.content());
      } on FormatException catch (problem) {
        final sendCopy = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(lib.t(
              'This note cannot be edited together',
              'Эту заметку нельзя редактировать вместе',
            )),
            content: Text(lib.t(
              'Shared editing supports text, lists, and checklists. Tables, files, drawings, internal links, and notes over 1 MiB are not supported. You can send a copy instead; the original will stay as it is.\n\n${problem.message}',
              'Совместное редактирование поддерживает текст, списки и чек-листы, но не таблицы, вложения, рисунки, ссылки на заметки и заметки больше 1 МиБ. Можно отправить копию; оригинал не изменится.',
            )),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(lib.t('Cancel', 'Отмена')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(lib.t('Send a copy', 'Отправить копию')),
              ),
            ],
          ),
        );
        if (sendCopy == true && mounted) {
          await showExportNoteDialog(note, share: true);
        }
        return;
      }
      final input = await promptForCollaboration(context, lib, joining: false);
      if (input == null || !mounted) return;
      link = await _collaboration.share(
        note,
        CollaborationAddress.parseServer(input.$1),
        input.$2,
      );
      if (!mounted) return;
      setState(() {});
    }
    final invitation = link.invitation;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brXl),
        title: Text(_collaborationTooltip(note)),
        content: Text(
          invitation == null
              ? lib.t(
                  'Changes sync with the owner. You can disconnect and keep your local copy.',
                  'Правки синхронизируются с владельцем. Можно отключиться и оставить локальную копию.',
                )
              : lib.t(
                  'Send the invitation to the people you want to edit with. Anyone who receives the link can edit.',
                  'Отправьте приглашение тем, с кем хотите работать. Любой, кто получит ссылку, сможет редактировать заметку.',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lib.t('Close', 'Закрыть')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'stop'),
            child: Text(invitation == null
                ? lib.t('Disconnect', 'Отключиться')
                : lib.t('Stop sharing', 'Закрыть доступ')),
          ),
          if (invitation != null)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'copy'),
              child: Text(lib.t('Copy invitation', 'Скопировать приглашение')),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'copy' && invitation != null) {
      await Clipboard.setData(ClipboardData(text: invitation));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(lib.t('Invitation copied', 'Приглашение скопировано')),
        ));
      }
    } else if (action == 'stop') {
      if (!await confirm(
        invitation == null
            ? lib.t('Disconnect from this note?', 'Отключиться от заметки?')
            : lib.t('Stop sharing this note?', 'Закрыть общий доступ?'),
        lib.t(
          'A local copy will remain. Changes will no longer sync.',
          'Локальная копия сохранится. Правки больше не будут синхронизироваться.',
        ),
      )) {
        return;
      }
      await _collaboration.stop(note);
      if (mounted) setState(() {});
    }
  }

  bool _choosingSyncProvider = false;

  /// Choice is mandatory before automatic exchange, but Back keeps the app
  /// locally usable without acknowledging or reactivating any cloud provider.
  Future<void> _chooseSyncProvider({bool fromSettings = false}) async {
    if (_choosingSyncProvider || !lib.syncProviderChoicePending) return;
    _choosingSyncProvider = true;
    try {
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SyncProviderChoiceDialog(
          russian: lib.ru,
          hasWebDavConfig: lib.hasWebDavConfig,
        ),
      );
      if (!mounted || choice == null) return;
      await lib.setActiveSyncProvider(
        choice == 'configureWebDav' ? 'none' : choice,
      );
      if (!mounted) return;
      if (choice == 'configureWebDav' && !fromSettings) {
        await settings();
      }
    } catch (e) {
      error(e);
    } finally {
      _choosingSyncProvider = false;
    }
  }

  Future<void> settings() async {
    final mobileSheet = AppMotion.useMobileMotion(context);
    Widget buildBody(BuildContext context, StateSetter update) {
      final scroll = SingleChildScrollView(
        physics: AppMotion.scrollPhysics(context),
        padding: mobileSheet
            ? const EdgeInsets.fromLTRB(16, 4, 16, PanelSpacing.bottom)
            : EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(AppIcons.link),
              title: Text(lib.t('Open shared note…', 'Открыть общую заметку…')),
              onTap: () => Navigator.pop(context, true),
            ),
            Text(
              lib.t('Appearance', 'Оформление'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: PanelSpacing.field),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'light',
                  icon: const Icon(Icons.light_mode_outlined, size: 16),
                  label: Text(lib.t('Light', 'Светлая')),
                ),
                ButtonSegment(
                  value: 'dark',
                  icon: const Icon(Icons.dark_mode_outlined, size: 16),
                  label: Text(lib.t('Dark', 'Тёмная')),
                ),
                ButtonSegment(
                  value: 'system',
                  label: Text(lib.t('System', 'Системная')),
                ),
              ],
              selected: {lib.theme},
              onSelectionChanged: (v) async {
                await lib.preference('theme', v.first);
                update(() {});
              },
            ),
            const SizedBox(height: PanelSpacing.field),
            Text(
              lib.t('Accent color', 'Акцентный цвет'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: PanelSpacing.field),
            LayoutBuilder(
              builder: (context, constraints) {
                final target = PanelSpacing.touch(context) ? 48.0 : 34.0;
                final count = FolioTheme.accents.length + 1;
                // Keep all seven choices in one row. On a narrow phone,
                // distribute the available width across their touch targets.
                final width = constraints.maxWidth;
                final gap = ((width - count * target) / (count - 1))
                    .clamp(0.0, PanelSpacing.tight)
                    .toDouble();
                final cell = ((width - (count - 1) * gap) / count)
                    .clamp(0.0, target)
                    .toDouble();
                final swatch = (cell - (cell < 34 ? 2 : 0))
                    .clamp(0.0, 34.0)
                    .toDouble();
                final glyph = swatch == 34 ? 18.0 : (swatch * .53);
                return Row(
                  key: const ValueKey('accent-color-row'),
                  spacing: gap,
                  children: [
                    for (final option in FolioTheme.accents)
                      Tooltip(
                        message: lib.t(option.en, option.ru),
                        excludeFromSemantics: true,
                        child: Semantics(
                          label: lib.t(option.en, option.ru),
                          button: true,
                          selected: lib.accent == option.id,
                          child: InkWell(
                            key: ValueKey('accent-${option.id}'),
                            borderRadius: BorderRadius.circular(20),
                            onTap: () async {
                              await lib.preference('accent', option.id);
                              update(() {});
                            },
                            child: SizedBox(
                              width: cell,
                              height: target,
                              child: Center(
                                child: Container(
                                  width: swatch,
                                  height: swatch,
                                  decoration: BoxDecoration(
                                    color: option.seed,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: lib.accent == option.id
                                          ? Theme.of(
                                              context,
                                            ).colorScheme.onSurface
                                          : Colors.transparent,
                                      width: 2.5,
                                    ),
                                  ),
                                  child: lib.accent == option.id
                                      ? Icon(
                                          Icons.check,
                                          size: glyph,
                                          color: FolioTheme.contrastingOnColor(
                                            option.seed,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Tooltip(
                      message: lib.t('Custom color', 'Свой цвет'),
                      excludeFromSemantics: true,
                      child: Semantics(
                        button: true,
                        selected: AccentHex.normalize(lib.accent) != null,
                        label:
                            '${lib.t('Custom color', 'Свой цвет')} ${lib.customAccentHex ?? ''}',
                        child: InkWell(
                          key: const ValueKey('accent-custom'),
                          borderRadius: BorderRadius.circular(20),
                          onTap: () async {
                            final initial =
                                lib.customAccentHex ??
                                AccentHex.fromArgb(
                                  FolioTheme.resolveAccent(
                                    lib.accent,
                                  ).seed.toARGB32(),
                                );
                            final chosen = await showDialog<String>(
                              context: context,
                              builder: (_) => CustomAccentDialog(
                                initialHex: initial,
                                russian: lib.language == 'ru',
                              ),
                            );
                            if (chosen == null || !context.mounted) return;
                            await guard(() => lib.setCustomAccent(chosen));
                            if (context.mounted) update(() {});
                          },
                          child: SizedBox(
                            width: cell,
                            height: target,
                            child: Center(
                              child: Container(
                                key: const ValueKey('accent-custom-swatch'),
                                width: swatch,
                                height: swatch,
                                decoration: BoxDecoration(
                                  color: lib.customAccentHex == null
                                      ? Theme.of(
                                          context,
                                        ).colorScheme.surfaceContainerHighest
                                      : FolioTheme.resolveAccent(
                                          lib.customAccentHex!,
                                        ).seed,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color:
                                        AccentHex.normalize(lib.accent) != null
                                        ? Theme.of(
                                            context,
                                          ).colorScheme.onSurface
                                        : Theme.of(
                                            context,
                                          ).colorScheme.outlineVariant,
                                    width:
                                        AccentHex.normalize(lib.accent) != null
                                        ? 2.5
                                        : 1,
                                  ),
                                ),
                                child: Icon(
                                  AccentHex.normalize(lib.accent) != null
                                      ? Icons.check
                                      : lib.customAccentHex == null
                                      ? Icons.add
                                      : Icons.edit_outlined,
                                  size: glyph,
                                  color: lib.customAccentHex == null
                                      ? Theme.of(context).colorScheme.onSurface
                                      : FolioTheme.contrastingOnColor(
                                          FolioTheme.resolveAccent(
                                            lib.customAccentHex!,
                                          ).seed,
                                        ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            if (Platform.isWindows) ...[
              const SizedBox(height: PanelSpacing.section),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    await lib.resetLayout();
                    if (mounted) setState(() => _libraryCollapsed = false);
                    update(() {});
                  },
                  icon: const Icon(Icons.view_column_outlined, size: 17),
                  label: Text(
                    lib.t('Reset panel widths', 'Сбросить ширину панелей'),
                  ),
                ),
              ),
            ],
            const SizedBox(height: PanelSpacing.field),
            CompactSettingsSwitch(
              title: Text(
                lib.t(
                  'Open last note on startup',
                  'Последняя заметка при запуске',
                ),
                style: const TextStyle(fontSize: 13),
              ),
              value: lib.openLastNoteOnStartup,
              onChanged: (v) async {
                await lib.preference('openLastNoteOnStartup', v.toString());
                update(() {});
              },
            ),
            CompactSettingsSwitch(
              title: Text(
                lib.t(
                  'Move completed tasks down',
                  'Выполненные задачи вниз',
                ),
                style: const TextStyle(fontSize: 13),
              ),
              value: lib.autoSortChecklists,
              onChanged: (v) async {
                await lib.preference('autoSortChecklists', v.toString());
                update(() {});
              },
            ),
            if (Platform.isWindows) ...[
              const SizedBox(height: PanelSpacing.field),
              const Divider(height: 1),
              const SizedBox(height: PanelSpacing.field),
              Text(
                lib.t(
                  'Quick Note & Browser Integration',
                  'Быстрая заметка и браузеры',
                ),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: PanelSpacing.tight),
              CompactSettingsSwitch(
                title: Text(
                  lib.t(
                    'Quick Note always on top',
                    'Быстрая заметка поверх окон',
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
                value: lib.quickNoteAlwaysOnTop,
                onChanged: (v) async {
                  await lib.preference('quickNoteAlwaysOnTop', v.toString());
                  await lib.syncQuickNoteHostSettings();
                  update(() {});
                },
              ),
              CompactSettingsSwitch(
                title: Text(
                  lib.t(
                    'Continue last Quick Note',
                    'Продолжать быструю заметку',
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
                value: lib.quickNoteResumeLast,
                onChanged: (v) async {
                  await lib.preference('quickNoteResumeLast', v.toString());
                  update(() {});
                },
              ),
              const SizedBox(height: PanelSpacing.tight),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue:
                    const [
                      'off',
                      'bottomRight',
                      'bottomLeft',
                      'topRight',
                      'topLeft',
                    ].contains(lib.quickNoteHotCorner)
                    ? lib.quickNoteHotCorner
                    : 'off',
                decoration: InputDecoration(
                  labelText: lib.t('Hot corner', 'Активный угол'),
                  isDense: true,
                ),
                items: [
                  DropdownMenuItem(
                    value: 'off',
                    child: Text(lib.t('Off', 'Выкл'), overflow: TextOverflow.ellipsis),
                  ),
                  DropdownMenuItem(
                    value: 'bottomRight',
                    child: Text(lib.t('Bottom right', 'Правый нижний'), overflow: TextOverflow.ellipsis),
                  ),
                  DropdownMenuItem(
                    value: 'bottomLeft',
                    child: Text(lib.t('Bottom left', 'Левый нижний'), overflow: TextOverflow.ellipsis),
                  ),
                  DropdownMenuItem(
                    value: 'topRight',
                    child: Text(lib.t('Top right', 'Правый верхний'), overflow: TextOverflow.ellipsis),
                  ),
                  DropdownMenuItem(
                    value: 'topLeft',
                    child: Text(lib.t('Top left', 'Левый верхний'), overflow: TextOverflow.ellipsis),
                  ),
                ],
                onChanged: (v) async {
                  if (v != null) {
                    await lib.preference('quickNoteHotCorner', v);
                    await lib.syncQuickNoteHostSettings();
                    update(() {});
                  }
                },
              ),
              const SizedBox(height: PanelSpacing.field),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Native.registerUriProtocol(true);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              lib.t(
                                'Registered note links for this Windows user',
                                'Ссылки на заметки зарегистрированы для текущего пользователя',
                              ),
                            ),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.link, size: 16),
                    label: Text(
                      lib.t('Enable note links', 'Включить ссылки на заметки'),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: LinkUtils.browserBookmarklet()),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              lib.t(
                                'Browser bookmarklet copied — add it to your bookmarks bar to save web links & selections to Quick Note.',
                                'Букмарклет скопирован — добавьте его в закладки браузера для сохранения ссылок и выделенного текста в Quick Note.',
                              ),
                            ),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                    label: Text(
                      lib.t(
                        'Copy browser bookmarklet',
                        'Скопировать букмарклет браузера',
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: PanelSpacing.field),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: lib.language,
              decoration: InputDecoration(labelText: lib.t('Language', 'Язык')),
              items: const [
                DropdownMenuItem(value: 'en', child: Text('English')),
                DropdownMenuItem(value: 'ru', child: Text('Русский')),
              ],
              onChanged: (v) async {
                if (v != null) {
                  await lib.preference('language', v);
                  update(() {});
                }
              },
            ),
            if (!Platform.isAndroid) ...[
              const SizedBox(height: PanelSpacing.section),
              const Divider(height: 1),
              const SizedBox(height: PanelSpacing.field),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('open-shortcuts-dialog'),
                  onPressed: () => _showShortcutsDialog(),
                  icon: const Icon(Icons.keyboard_rounded, size: 18),
                  label: Text(
                    lib.t('Keyboard shortcuts…', 'Настройка горячих клавиш…'),
                  ),
                ),
              ),
            ],
            const SizedBox(height: PanelSpacing.field),
            const Divider(height: 1),
            const SizedBox(height: PanelSpacing.field),
            Text(
              lib.t('Keep a copy', 'Резервная копия'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: PanelSpacing.item),
            Text(
              lib.t(
                'Notes and attachments. Protected notes open only with this Windows account or Android installation.',
                'Заметки и вложения. Защищённые заметки открываются только в этой учётной записи Windows или установке Android.',
              ),
              style: const TextStyle(fontSize: 12, height: 1.35),
            ),
            const SizedBox(height: PanelSpacing.item),
            Wrap(
              spacing: 10,
              children: [
                OutlinedButton.icon(
                  onPressed: () => guard(() => lib.backup()),
                  icon: const Icon(Icons.save_alt, size: 17),
                  label: Text(lib.t('Export backup', 'Экспорт копии')),
                ),
                if(!mangoDriveQaMode) OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    import();
                  },
                  icon: const Icon(Icons.file_upload_outlined, size: 17),
                  label: Text(lib.t('Import', 'Импорт')),
                ),
              ],
            ),
            const SizedBox(height: PanelSpacing.field),
            const Divider(height: 1),
            const SizedBox(height: PanelSpacing.field),
            ListenableBuilder(
              listenable:lib,
              builder:(context,_)=>Text(
                lib.t('Sync provider: ', 'Способ синхронизации: ')+
                  switch(lib.syncProvider) {
                    'webdav' when lib.hasWebDavConfig=>'Nextcloud / WebDAV',
                    _=>lib.t('None','Не настроен'),
                  },
                key:const ValueKey('active-sync-provider'),
                style:TextStyle(color:Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
            if (lib.syncProviderChoicePending)
              OutlinedButton(
                key: const ValueKey('resolve-sync-provider-choice'),
                onPressed: () async {
                  await _chooseSyncProvider(fromSettings: true);
                  update(() {});
                },
                child: Text(lib.t('Choose sync provider', 'Выбрать способ синхронизации')),
              ),
            const SizedBox(height:PanelSpacing.field),
            if(!mangoDriveQaMode) WebDavSettings(
              library: lib,
              onSynced: () {
                if (mounted) setState(() => selected = null);
              },
            ),
            const SizedBox(height: PanelSpacing.section),
            Container(
              key: const ValueKey('settings-version-card'),
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: PanelSpacing.field,
              ),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: AppRadii.brMd,
                border: Border.all(
                  color: Theme.of(
                    context,
                  ).colorScheme.outlineVariant.withValues(alpha: .45),
                ),
              ),
              child: Column(
                children: [
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (Platform.isAndroid || lib.androidSpeechFlavor)
                        Text(
                          'Mango',
                          key: const ValueKey('android-flavor-label'),
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                        )
                      else
                        const FocusBrand(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: .14),
                          borderRadius: AppRadii.brPill,
                        ),
                        child: Text(
                          '${lib.t('Version', 'Версия')} $kAppVersion',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (Platform.isAndroid || lib.androidSpeechFlavor) ...[
                    const SizedBox(height: PanelSpacing.tight),
                    Text(
                      lib.androidSpeechFlavor
                          ? lib.t('Offline transcription · Nextcloud / WebDAV',
                              'Офлайн-распознавание · Nextcloud / WebDAV')
                          : 'Nextcloud / WebDAV',
                      key: const ValueKey('android-flavor-capabilities'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 11),
                    ),
                  ],
                  if (recognitionLegalNotice != null)
                    recognitionLegalNotice!(context, lib.t),
                  const SizedBox(height: PanelSpacing.tight),
                  Text(
                    '${lib.portableMode ? lib.t('Portable', 'Портативная версия') : lib.t('Local storage', 'Локальное хранилище')}\n${lib.dataDirectory}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      if (mobileSheet) {
        final cs = Theme.of(context).colorScheme;
        return Column(
          key: const ValueKey('settings-dialog'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, PanelSpacing.item),
              child: Row(
                children: [
                  const SizedBox(width: 48),
                  Expanded(
                    child: Text(
                      lib.t('Your workspace', 'Ваше пространство'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  AnimatedPressScale(
                    haptic: true,
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: cs.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.check_rounded,
                        size: 20,
                        color: cs.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(child: scroll),
          ],
        );
      }
      return AlertDialog(
        key: const ValueKey('settings-dialog'),
        backgroundColor: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
        actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        title: Row(
          children: [
            const Icon(AppIcons.settings, size: 20),
            const SizedBox(width: 12),
            Expanded(child: Text(lib.t('Your workspace', 'Ваше пространство'))),
          ],
        ),
        content: SizedBox(width: 530, child: scroll),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(lib.t('Done', 'Готово')),
          ),
        ],
      );
    }

    final joinShared = mobileSheet
      ? await AppMotion.showStackedSheet<bool>(
        context: context,
        maxHeightFactor: 0.90,
        builder: (ctx) => StatefulBuilder(builder: buildBody),
      )
      : await AppMotion.showDialogAnimated<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(builder: buildBody),
      );
    if (joinShared == true && mounted) await guard(_joinSharedNote);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updateHandoffPoll?.cancel();
    _noticeTimer?.cancel();
    _releaseStartupTimer?.cancel();
    _releaseChecker?.removeListener(_observeUpdateRelease);
    _releaseChecker?.dispose();
    _automaticUpdater?.dispose();
    FocusManager.instance.removeLateKeyEventHandler(_focusEscapeFallback);
    _voiceFolder = null;
    _clearPendingWidgetVoice();
    _voiceWidgetOpen = _voiceWidgetAllowed = false;
    _workspaceVoice.removeListener(_voicePhaseChanged);
    _workspaceVoice.dispose();
    _collaboration.dispose();
    _foldersScroll.dispose();
    _tagsScroll.dispose();
    _activeSection.dispose();
    search.dispose();
    searchFocus.dispose();
    sidebarFocus.dispose();
    listFocus.dispose();
    _workspaceFocus.dispose();
    _openSwipeNoteId.dispose();
    _folderHeadingCtrl.dispose();
    _folderHeadingFocus.dispose();
    super.dispose();
  }
}

class _WorkspaceFocusModeIntent extends Intent {
  const _WorkspaceFocusModeIntent();
}


class _NewIntent extends Intent {
  const _NewIntent();
}

class _NewFolderIntent extends Intent {
  const _NewFolderIntent();
}

class _DuplicateIntent extends Intent {
  const _DuplicateIntent();
}

class _SearchIntent extends Intent {
  const _SearchIntent();
}

class _SettingsIntent extends Intent {
  const _SettingsIntent();
}

class _CloseWindowIntent extends Intent {
  const _CloseWindowIntent();
}

class _FocusMainIntent extends Intent {
  const _FocusMainIntent();
}

class _QuickNoteIntent extends Intent {
  const _QuickNoteIntent();
}

class _NavBackIntent extends Intent {
  const _NavBackIntent();
}

class _NavForwardIntent extends Intent {
  const _NavForwardIntent();
}

class _ToggleSidebarIntent extends Intent {
  const _ToggleSidebarIntent();
}

class _ToggleFullscreenIntent extends Intent {
  const _ToggleFullscreenIntent();
}

class _RenameIntent extends Intent {
  const _RenameIntent();
}

class _CyclePaneIntent extends Intent {
  const _CyclePaneIntent();
}

class _EscapeIntent extends Intent {
  const _EscapeIntent();
}

class _NoteDrag {
  final List<String> noteIds;
  const _NoteDrag(this.noteIds);
}

class _FolderDrag {
  final String folderId;
  const _FolderDrag(this.folderId);
}

/// Compact color-coded status dot for WebDAV sync (green = synced, pulsing
/// amber = syncing, steady amber = pending, red = error, muted = idle).
/// Tapping triggers an immediate sync; long-pressing opens Settings.
class _SyncStatusDot extends StatefulWidget {
  final Library lib;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool compact;

  const _SyncStatusDot({
    super.key,
    required this.lib,
    required this.onTap,
    this.onLongPress,
    this.compact = true,
  });

  @override
  State<_SyncStatusDot> createState() => _SyncStatusDotState();
}

class _SyncStatusDotState extends State<_SyncStatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    widget.lib.addListener(_onLibChange);
  }

  void _onLibChange() {
    if (!mounted) return;
    _syncAnimation();
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _SyncStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lib != widget.lib) {
      oldWidget.lib.removeListener(_onLibChange);
      widget.lib.addListener(_onLibChange);
    }
    _syncAnimation();
  }

  void _syncAnimation() {
    final shouldPulse =
        widget.lib.syncing && !MediaQuery.disableAnimationsOf(context);
    if (shouldPulse) {
      if (!_pulseCtrl.isAnimating) {
        _pulseCtrl.repeat();
      }
    } else if (_pulseCtrl.isAnimating || _pulseCtrl.value != 0.0) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  void dispose() {
    widget.lib.removeListener(_onLibChange);
    _pulseCtrl.dispose();
    super.dispose();
  }

  String _formatTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final amber = dark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
    final green = dark ? const Color(0xFF4ADE80) : const Color(0xFF16A34A);

    final Color dotColor;
    final String tip;
    if (!lib.hasActiveSyncConfig) {
      dotColor = cs.onSurfaceVariant.withValues(alpha: .65);
      tip = lib.t(
        'Sync is not set up · Open settings',
        'Синхронизация не настроена · Открыть настройки',
      );
    } else if (lib.syncing) {
      dotColor = amber;
      tip = lib.t('Syncing…', 'Синхронизация…');
    } else if (lib.lastSyncError.isNotEmpty) {
      dotColor = cs.error;
      tip = lib.t(
        'Sync error: ${lib.lastSyncError}\nTap to retry · Hold for Settings',
        'Ошибка синхронизации: ${lib.lastSyncError}\nНажмите для повтора · Удерживайте для настроек',
      );
    } else if (lib.webDavConflictCount > 0) {
      dotColor = amber;
      tip = lib.t(
        'Sync conflicts preserved as separate notes: ${lib.webDavConflictCount}',
        'Конфликты сохранены отдельными заметками: ${lib.webDavConflictCount}',
      );
    } else if (lib.syncPending || lib.hasUnsyncedSyncChanges) {
      dotColor = amber;
      tip = lib.saving
          ? lib.t('Saving on this device…', 'Сохранение на устройстве…')
          : lib.saveFailed
          ? lib.t('Local save failed', 'Не удалось сохранить на устройстве')
          : lib.t(
              'Saved on this device · Not yet synced',
              'Сохранено на устройстве · Ещё не синхронизировано',
            );
    } else if (lib.lastSyncedAt != null) {
      dotColor = green;
      final at = _formatTime(lib.lastSyncedAt!);
      tip = lib.t(
        'Synced at $at · Tap to sync now',
        'Синхронизировано в $at · Нажмите для синхронизации',
      );
    } else {
      dotColor = cs.onSurfaceVariant.withValues(alpha: 0.45);
      tip = lib.t(
        'WebDAV ready · Tap to sync',
        'WebDAV настроен · Нажмите для синхронизации',
      );
    }

    final size = widget.compact ? 30.0 : 36.0;
    return Semantics(
      button: true,
      label: tip,
      child: Tooltip(
        message: tip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: AppRadii.brPill,
            onTap: lib.syncing ? null : widget.onTap,
            onLongPress: widget.onLongPress,
            child: SizedBox(
              width: size,
              height: size,
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedBuilder(
                        animation: _pulseCtrl,
                        builder: (context, _) {
                          final v = _pulseCtrl.value;
                          if (!lib.syncing || v <= 0.001) {
                            return const SizedBox.shrink();
                          }
                          final scale = 1.0 + v * 1.15;
                          final alpha = (1.0 - v) * 0.48;
                          return Transform.scale(
                            scale: scale,
                            child: Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: dotColor.withValues(alpha: alpha),
                              ),
                            ),
                          );
                        },
                      ),
                      AnimatedContainer(
                        key: const ValueKey('sync-status-fill'),
                        duration: AppMotion.duration(context, AppMotion.fast),
                        curve: AppMotion.enterCurve,
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: dotColor,
                          boxShadow: [
                            if (lib.hasActiveSyncConfig &&
                                (lib.syncing ||
                                    lib.lastSyncError.isNotEmpty ||
                                    lib.lastSyncedAt != null))
                              BoxShadow(
                                color: dotColor.withValues(
                                  alpha: dark ? 0.42 : 0.28,
                                ),
                                blurRadius: 5,
                                spreadRadius: 0.5,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
