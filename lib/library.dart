import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'data/attachment_store.dart';
import 'data/accent_color.dart';
import 'data/migrations.dart';
import 'data/note_search_index.dart';
import 'data/note_grouping.dart';
import 'data/search_query.dart';
import 'data/notes_backup.dart';
import 'data/shortcut_config.dart';
import 'data/smart_folder_rules.dart';
import 'data/tag_tone.dart';
import 'data/webdav_incremental.dart' as dav;
import 'data/google_drive_api.dart';
import 'data/google_drive_diagnostics.dart';
import 'data/google_drive_sync.dart';
import 'data/google_drive_qa_profile.dart';
import 'sync/google_drive_auth.dart';
import 'database.dart';
import 'editor/link_utils.dart';
import 'editor/list_table_utils.dart';
import 'models.dart';
import 'platform.dart';

part 'data/library_google_drive.dart';

List<Note> _restoreNotes(List<String> rows) =>
    rows.map(Note.fromStorage).toList();

class SortConfig {
  final String by;
  final bool asc;
  final bool isCustom;

  const SortConfig({
    required this.by,
    required this.asc,
    required this.isCustom,
  });
}

class WebDavCheckResult {
  final bool ok;
  final int statusCode;
  final int latencyMs;
  final bool fileExists;
  final bool supportsEtag;
  final String message;

  const WebDavCheckResult({
    required this.ok,
    required this.statusCode,
    required this.latencyMs,
    required this.fileExists,
    required this.supportsEtag,
    required this.message,
  });

  bool canConnect({required bool incremental}) =>
      ok && (!incremental || !fileExists || supportsEtag);
}

class AttachmentCatalogItem {
  final String id;
  final Note note;
  final Map<String, dynamic> block;
  final String kind; // 'image' | 'pdf' | 'file' | 'drawing' | 'link'
  final String title;
  final String subtitle;
  final int sizeBytes;
  final int updatedAt;

  const AttachmentCatalogItem({
    required this.id,
    required this.note,
    required this.block,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.sizeBytes,
    required this.updatedAt,
  });
}

class Library extends ChangeNotifier {
  Library({
    NoteSearchIndex? searchIndex,
    GoogleDriveAuth? driveAuth,
    DriveSyncStore Function(DriveAccount account)? driveStoreFactory,
    bool androidSpeechFlavor = false,
  }) : androidSpeechFlavor = const bool.fromEnvironment('MANGO_ANDROID_SPEECH_FLAVOR') ||
           androidSpeechFlavor,
       _noteSearchIndex = searchIndex ?? NoteSearchIndex(),
       _providedDriveAuth = driveAuth,
       _driveStoreFactory = driveStoreFactory;

  /// Fixed at build time on Android. The constructor permits a fixture to
  /// exercise the flavor upgrade on desktop without opening real services.
  final bool androidSpeechFlavor;
  // Archived for all editions. No environment flag or saved profile can enable it.
  bool get googleDriveAvailable => false;
  bool _syncProviderChoicePending = false;
  bool get syncProviderChoicePending => _syncProviderChoicePending;
  final GoogleDriveAuth? _providedDriveAuth;
  final DriveSyncStore Function(DriveAccount account)? _driveStoreFactory;
  late final GoogleDriveAuth _googleDriveAuth =
      _providedDriveAuth ?? (throw StateError('Google authorization is archived.'));
  GoogleDriveAuth get googleDriveAuth {
    this._requireGoogleDriveAvailable();
    return _googleDriveAuth;
  }

  static const double defaultSidebarWidth = 236;
  static const double defaultListWidth = 318;
  static const double defaultOutlineWidth = 236;
  final db = NoteDatabase();
  late AttachmentStore attachments;
  String dataDirectory = '';
  bool portableMode = false;
  int schemaVersion = 0;

  final notes = <Note>[], folders = <Folder>[];
  final _linkTargets = Expando<({int updated, Set<String> ids})>();
  String language = 'en',
      theme = 'light',
      accent = 'amber',
      sort = 'updated',
      status = '';
  String? customAccentHex;
  bool sortAsc = false;
  final Map<String, ({String by, bool asc})> viewSorts = {};
  final Map<String, String> viewGroups = {}; // viewId -> 'date' | 'tags' | 'none'
  String defaultGroupBy = 'date';
  bool compactNoteList = false;
  bool openLastNoteOnStartup = false;
  String? lastOpenedNoteId;
  double sidebarWidth = defaultSidebarWidth;
  double listWidth = defaultListWidth;
  double outlineWidth = defaultOutlineWidth;
  bool showOutline = false;
  bool showFolders = true;
  bool showGlobalTags = true;
  bool showSystemFolders = true;
  bool typographicReplacements = true;
  bool autoCorrect = true;
  bool autoSortChecklists = false;
  String tagMatchMode = 'all'; // 'all' (AND) | 'any' (OR)
  final _tagColors = <String, TagTone>{};
  final _driveTagVersions = <String, int>{};
  bool quickNoteAlwaysOnTop = true;
  bool quickNoteResumeLast = true;
  String quickNoteHotCorner = 'off';
  String quickNoteHotkey = 'Ctrl+Alt+Q';
  Map<String, String> customShortcuts = {};
  List<String> customDictionary = [];
  bool saving = false;
  bool saveFailed = false;
  final Set<String> _failedNoteIds = {};
  final Map<String, ({String? snapshot, Map<String, dynamic> record, bool encrypt, Note note})> _coalescedSaves = {};
  final Map<String, ({String data, String relPath, int size, String sha256, String mime})> _savedFileCache = {};
  int _pendingSaves = 0;
  Future<void> _queue = Future.value();
  final _pendingOpened = <Note, int>{};
  Timer? _openedTimer;
  Timer? _timer;
  Timer? _editSyncTimer;
  String webDavUrl = '';
  String webDavUser = '';
  String webDavPassword = '';
  bool webDavSyncOnStartup = true;
  bool webDavSyncOnEdit = false;
  // Old installations default to their existing WebDAV connection. Stored
  // credentials for an inactive provider never start background exchange.
  String syncProvider = 'webdav';
  DriveAccount? googleDriveAccount;
  String? googleDriveFolderId;
  bool googleDriveHasHistory = false;
  bool googleDriveSyncOnStartup = true;
  bool googleDriveSyncOnEdit = true;
  bool _connectingGoogleDrive = false;
  bool _switchingSyncProvider = false;
  bool _driveAuthPaused = false;
  DateTime? _driveRetryAt;
  int _syncedDriveRevision = -1;
  final _driveCommitCache = <String,List<int>>{};
  int? lastSyncedAt;
  String lastSyncError = '';
  bool _applyingRemoteMerge = false;
  bool _pendingEditSync = false;
  final unlocked = <String>{};

  bool get hasWebDavConfig =>
      webDavUrl.trim().isNotEmpty &&
      webDavUser.trim().isNotEmpty &&
      webDavPassword.isNotEmpty;

  bool get hasGoogleDriveConfig =>
      googleDriveAccount != null && googleDriveFolderId?.isNotEmpty == true;
  bool get hasActiveSyncConfig => !syncProviderChoicePending && (switch(syncProvider) {
    'googleDrive' => googleDriveAvailable && hasGoogleDriveConfig,
    'webdav' => hasWebDavConfig,
    _ => false,
  });
  bool get activeSyncOnStartup => !syncProviderChoicePending &&
      (syncProvider=='googleDrive'
      ? googleDriveAvailable && googleDriveSyncOnStartup : webDavSyncOnStartup);
  bool get activeSyncOnEdit => !syncProviderChoicePending &&
      (syncProvider=='googleDrive'
      ? googleDriveAvailable && googleDriveSyncOnEdit : webDavSyncOnEdit);
  bool get hasUnsyncedSyncChanges => hasActiveSyncConfig &&
      _localWebDavRevision != (syncProvider=='googleDrive'
          ? _syncedDriveRevision : _syncedWebDavRevision);
  bool get changingSyncProvider => _connectingGoogleDrive ||
      _connectingWebDav || _switchingSyncProvider;
  void _notifyDriveListeners() => notifyListeners();

  bool get ru => language == 'ru';
  String t(String en, String russian) => ru ? russian : en;

  bool get hasCallRecordings => notes.any(
    (n) =>
        !n.purged &&
        n.deleted == null &&
        (n.folder == SystemFolders.callRecordings ||
            n.source == 'call_recording'),
  );

  /// Returns all unique normalized tags currently used by active, unprotected notes
  /// (unused tags are automatically hidden).
  List<String> tags() {
    final found = <String>{};
    for (final n in notes) {
      if (!n.purged && n.deleted == null && !n.locked) {
        found.addAll(n.tagSet);
      }
    }
    return found.toList()..sort();
  }

  /// A local appearance preference, independent of note content and sync.
  TagTone? tagColorFor(String tag) => _tagColors[TagTone.preferenceKey(tag)];

  Future<void> setTagColor(String tag, TagTone? tone) async {
    final key = TagTone.preferenceKey(tag);
    if (key == null || _tagColors[key] == tone) return;
    final now=DateTime.now().millisecondsSinceEpoch;
    final prior=_driveTagVersions[key]??0;
    final updated=now>prior?now:prior+1;
    // Keep an explicit version even when the tone is reset. It is the
    // tombstone needed to synchronize a manual reset on another device.
    await _writeWebDavSettings({
      key: tone?.name ?? '',
      'driveTagVersion:${key.substring(TagTone.preferencePrefix.length)}':updated.toString(),
    });
    if(tone==null) {
      _tagColors.remove(key);
    } else {
      _tagColors[key]=tone;
    }
    _driveTagVersions[key]=updated;
    _scheduleEditSync();
    notifyListeners();
  }

  Future<void> _loadTagColors() async {
    final prefix = TagTone.preferencePrefix;
    final entries = await db.query(
      "SELECT id || ':' || value FROM settings WHERE id GLOB '$prefix*'",
    );
    _tagColors.clear();
    for (final entry in entries) {
      final split = entry.lastIndexOf(':');
      if (split != prefix.length + 64) continue;
      final tone = TagTone.fromId(entry.substring(split + 1));
      if (tone != null) _tagColors[entry.substring(0, split)] = tone;
    }
  }

  /// Finds the most recently edited unlocked Quick Note (when [forceNew] is false
  /// and [quickNoteResumeLast] is enabled), or creates a new Quick Note.
  Note openOrCreateQuickNote({bool forceNew = false}) {
    if (!forceNew && quickNoteResumeLast) {
      final existing =
          notes
              .where(
                (n) =>
                    !n.purged &&
                    n.deleted == null &&
                    !n.locked &&
                    (n.folder == SystemFolders.quickNotes ||
                        n.source == 'quick'),
              )
              .toList()
            ..sort((a, b) => b.updated.compareTo(a.updated));
      if (existing.isNotEmpty) return existing.first;
    }
    return create(SystemFolders.quickNotes, 'quick');
  }

  /// Automatically synchronizes displayed titles of all `|auto` internal links
  /// across the library whenever a note or section heading is renamed.
  int syncInternalLinks() {
    int updatedCount = 0;
    for (final host in notes) {
      if (host.purged || host.locked) continue;
      if (LinkUtils.syncNoteLinkTitles(host, notes)) {
        updatedCount++;
        changed(host);
      }
    }
    if (updatedCount > 0) notifyListeners();
    return updatedCount;
  }

  /// Applies native Windows Quick Note host settings (hotkey, hot corner, TopMost).
  Future<void> syncQuickNoteHostSettings() async {
    await Native.configureQuickNote(
      hotkey: quickNoteHotkey,
      hotCorner: quickNoteHotCorner,
      alwaysOnTop: quickNoteAlwaysOnTop,
    );
  }

  void clearStatus() {
    if (!saveFailed) status = '';
    notifyListeners();
  }

  Future<void> retrySaving() async {
    await flush();
    saveFailed = false;
    _failedNoteIds.clear();
    status = '';
    for (final n in notes) {
      changed(n);
    }
    for (final f in folders) {
      try {
        await folderSave(f);
      } catch (e) {
        saveFailed = true;
        status = e.toString();
      }
    }
    await flush();
    notifyListeners();
  }

  String shortcutFor(String actionId) {
    if (actionId == 'quickNote') return quickNoteHotkey;
    final custom = customShortcuts[actionId];
    if (custom != null && custom.isNotEmpty) return custom;
    return kShortcutSpecs
            .where((s) => s.id == actionId)
            .firstOrNull
            ?.defaultCombo ??
        '';
  }

  Future<void> setShortcut(String actionId, String combo) async {
    if (actionId == 'quickNote') {
      quickNoteHotkey = combo;
      customShortcuts['quickNote'] = combo;
      await db.setting('quickNoteHotkey', combo);
      await db.setting('shortcuts', jsonEncode(customShortcuts));
      await syncQuickNoteHostSettings();
    } else {
      customShortcuts[actionId] = combo;
      await db.setting('shortcuts', jsonEncode(customShortcuts));
    }
    notifyListeners();
  }

  Future<void> resetShortcuts() async {
    customShortcuts.clear();
    quickNoteHotkey = 'Ctrl+Alt+Q';
    await db.setting('quickNoteHotkey', quickNoteHotkey);
    await db.setting('shortcuts', '{}');
    await syncQuickNoteHostSettings();
    notifyListeners();
  }

  void _loadShortcuts(String? raw) {
    customShortcuts.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = Map<String, dynamic>.from(jsonDecode(raw));
      for (final e in decoded.entries) {
        if (e.value is String && (e.value as String).isNotEmpty) {
          customShortcuts[e.key] = e.value as String;
        }
      }
      if (customShortcuts.containsKey('quickNote')) {
        quickNoteHotkey = customShortcuts['quickNote']!;
      }
    } catch (_) {}
  }

  String noteCount(int n) {
    if (!ru) return '$n ${n == 1 ? 'note' : 'notes'}';
    final tail = n % 100;
    return '$n ${tail >= 11 && tail <= 14
        ? 'заметок'
        : n % 10 == 1
        ? 'заметка'
        : n % 10 >= 2 && n % 10 <= 4
        ? 'заметки'
        : 'заметок'}';
  }

  Future<void> open({String? directory}) async {
    dataDirectory = directory ?? await Native.directory();
    portableMode = await Native.isPortable();
    if(Platform.isWindows) {
      await verifyDriveQaProfile(dataDirectory,
        qa:mangoDriveQaMode,isolated:portableMode || directory!=null);
    }
    await db.open(dataDirectory);
    attachments = AttachmentStore(dataDirectory);
    schemaVersion = await DatabaseMigrations.run(
      db,
      dataDirectory,
      attachments,
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS attachment_cleanup '
      '(rel_path TEXT PRIMARY KEY)',
    );
    await _finishAttachmentCleanup(sweepUnreferenced: true);

    notes.addAll(await compute(_restoreNotes, await db.query(
      "SELECT payload FROM records WHERE kind='note'",
    )));
    // Load persisted recently-opened timestamps.
    final recentRows = await db.query(
      'SELECT note_id || ":" || opened_at FROM recent_notes',
    );
    final recentMap = <String, int>{};
    for (final row in recentRows) {
      final sep = row.lastIndexOf(':');
      if (sep > 0) {
        final ts = int.tryParse(row.substring(sep + 1));
        if (ts != null) recentMap[row.substring(0, sep)] = ts;
      }
    }
    for (final n in notes) {
      final ts = recentMap[n.id];
      if (ts != null && (n.openedAt == null || ts > n.openedAt!)) {
        n.openedAt = ts;
      }
    }

    folders.addAll(
      (await db.query(
        "SELECT payload FROM records WHERE kind='folder'",
      )).map((s) => Folder.from(jsonDecode(s))),
    );
    if (!folders.any((f) => f.id == 'notes')) {
      final folder = Folder(id: 'notes', name: 'Notes', order: -1000);
      folders.add(folder);
      await db.put(folder.id, 'folder', folder.json());
    }
    language = await db.getSetting('language') ?? 'en';
    theme = await db.getSetting('theme') ?? 'light';
    _loadAccent(await db.getSetting('accent'), await db.getSetting('customAccentHex'));
    sort = await db.getSetting('sort') ?? 'updated';
    sortAsc = (await db.getSetting('sortAsc') ?? 'false') == 'true';
    _loadViewSorts(await db.getSetting('viewSorts'));
    _loadViewGroups(await db.getSetting('viewGroups'));
    final dg = await db.getSetting('defaultGroupBy');
    defaultGroupBy = const ['date', 'tags', 'none'].contains(dg) ? dg! : 'date';
    compactNoteList = (await db.getSetting('compactNoteList')) == 'true';
    openLastNoteOnStartup =
        (await db.getSetting('openLastNoteOnStartup') ?? 'false') == 'true';
    lastOpenedNoteId = await db.getSetting('lastOpenedNoteId');
    sidebarWidth =
        (double.tryParse(await db.getSetting('sidebarWidth') ?? '') ??
                defaultSidebarWidth)
            .clamp(180.0, 380.0);
    listWidth =
        (double.tryParse(await db.getSetting('listWidth') ?? '') ??
                defaultListWidth)
            .clamp(240.0, 520.0);
    outlineWidth =
        (double.tryParse(await db.getSetting('outlineWidth') ?? '') ??
                defaultOutlineWidth)
            .clamp(168.0, 360.0);
    showOutline = (await db.getSetting('showOutline')) == 'true';
    showFolders = (await db.getSetting('showFolders') ?? 'true') != 'false';
    showGlobalTags = (await db.getSetting('showGlobalTags')) != 'false';
    showSystemFolders = (await db.getSetting('showSystemFolders')) != 'false';
    typographicReplacements =
        (await db.getSetting('typographicReplacements') ?? 'true') != 'false';
    autoCorrect = (await db.getSetting('autoCorrect') ?? 'true') != 'false';
    autoSortChecklists =
        (await db.getSetting('autoSortChecklists') ?? 'false') == 'true';
    final tm = await db.getSetting('tagMatchMode');
    tagMatchMode = tm == 'any' ? 'any' : 'all';
    await _loadTagColors();
    await this._loadDriveTagVersions();
    quickNoteAlwaysOnTop =
        (await db.getSetting('quickNoteAlwaysOnTop') ?? 'true') != 'false';
    quickNoteResumeLast =
        (await db.getSetting('quickNoteResumeLast') ?? 'true') != 'false';
    quickNoteHotCorner = await db.getSetting('quickNoteHotCorner') ?? 'off';
    quickNoteHotkey = await db.getSetting('quickNoteHotkey') ?? 'Ctrl+Alt+Q';
    _loadShortcuts(await db.getSetting('shortcuts'));
    _loadCustomDictionary(await db.getSetting('customDictionary'));
    webDavUrl = await db.getSetting('webDavUrl') ?? '';
    webDavUser = await db.getSetting('webDavUser') ?? '';
    webDavSyncOnStartup =
        (await db.getSetting('webDavSyncOnStartup') ?? 'true') != 'false';
    webDavSyncOnEdit =
        (await db.getSetting('webDavSyncOnEdit') ?? 'false') == 'true';
    final passCipher = await db.getSetting('webDavPassCipher');
    if (passCipher != null && passCipher.isNotEmpty) {
      webDavPassword = await Native.unprotectSecret(passCipher) ?? '';
    } else {
      webDavPassword = '';
    }

    await this._loadGoogleDriveConfig();

    // Keep tombstones so synchronization cannot resurrect permanently removed notes.
    for (final n in notes.where((n) => n.deleted != null && !n.purged)) {
      if (DateTime.now().millisecondsSinceEpoch - n.deleted! >
          const Duration(days: 30).inMilliseconds) {
        n.purged = true;
        n.blocks = [];
        n.title = '';
        n.tags = '';
        n.cipher = '';
        n.locked = false;
        n.updated = DateTime.now().millisecondsSinceEpoch;
        await _attachmentTransaction((_) async {
          await db.put(n.id, 'note', n.json());
          await _removeStoredAttachmentsForNote(n.id);
        });
        await _finishAttachmentCleanup();
      }
    }
    notifyListeners();
  }

  Future<void> _hydrateAttachments(
    Note n, {
    bool requireBytes = false,
    int? maxInlineBytes,
  }) async {
    if (n.locked || n.purged) return;
    for (final b in n.blocks) {
      if (b['type'] == 'file' &&
          (b['data'] == null || (b['data'] as String).isEmpty) &&
          b['relPath'] is String) {
        final knownSize = (b['size'] as num?)?.toInt();
        if (!requireBytes &&
            maxInlineBytes != null &&
            knownSize != null &&
            knownSize > maxInlineBytes) {
          continue;
        }
        final data = await attachments.readBase64(b['relPath'] as String);
        if (data != null) {
          b['data'] = data;
        }
      }
      if (requireBytes && b['type'] == 'file' && b['data'] is! String) {
        throw StateError(t('Attachment content is missing.', 'Файл вложения отсутствует.'));
      }
    }
  }

  /// Lazily loads any managed binary attachments for a note on demand (e.g. on open/export).
  Future<void> ensureNoteAttachmentsLoaded(
    Note n, {
    bool requireBytes = false,
  }) async {
    bool hydratedAny = false;
    if (!n.locked && !n.purged) {
      for (final b in n.blocks) {
        if (b['type'] == 'file' &&
            (b['data'] == null || (b['data'] as String).isEmpty) &&
            b['relPath'] is String) {
          final data = await attachments.readBase64(b['relPath'] as String);
          if (data != null) {
            b['data'] = data;
            hydratedAny = true;
          }
        }
        if (requireBytes && b['type'] == 'file' && b['data'] is! String) {
          throw StateError(
            t('Attachment content is missing.', 'Файл вложения отсутствует.'),
          );
        }
      }
    }
    if (hydratedAny) notifyListeners();
  }

  /// Returns every concrete attachment (images, files, PDFs, drawings, link cards)
  /// across all active unprotected notes, paired with its source note metadata.
  List<AttachmentCatalogItem> attachmentCatalog({
    String category = 'all',
    String query = '',
  }) {
    final q = query.trim().toLowerCase();
    final items = <AttachmentCatalogItem>[];
    for (final n in notes) {
      if (n.purged || n.deleted != null || n.locked) continue;
      for (final b in n.readBlocks) {
        final type = b['type'] as String? ?? '';
        String? kind;
        String title = '';
        String subtitle = '';
        int sizeBytes = (b['size'] as num?)?.toInt() ?? 0;
        if (type == 'file') {
          final name = (b['name'] as String?) ?? 'Attachment';
          title = name;
          final lower = name.toLowerCase();
          final mime = (b['mime'] as String? ?? '').toLowerCase();
          if (mime.startsWith('image/') ||
              RegExp(r'\.(png|jpe?g|gif|webp|bmp|heic|heif|avif)$').hasMatch(lower)) {
            kind = 'image';
          } else if (mime == 'application/pdf' || lower.endsWith('.pdf')) {
            kind = 'pdf';
          } else if (mime.startsWith('audio/') ||
              RegExp(r'\.(mp3|wav|m4a|aac|ogg|opus|flac)$').hasMatch(lower)) {
            kind = 'audio';
          } else if (mime.startsWith('video/') ||
              RegExp(r'\.(mp4|mov|webm|mkv|avi|m4v)$').hasMatch(lower)) {
            kind = 'video';
          } else {
            kind = 'file';
          }
          if (sizeBytes == 0 && b['data'] is String) {
            sizeBytes = ((b['data'] as String).length * 3) ~/ 4;
          }
          subtitle = sizeBytes >= 1024 * 1024
              ? '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
              : '${(sizeBytes / 1024).ceil()} KB';
        } else if (type == 'drawing' && (b['strokes'] as List? ?? []).isNotEmpty) {
          kind = 'drawing';
          title = t('Sketch', 'Рисунок');
          final count = (b['strokes'] as List).length;
          subtitle = t('$count strokes', '$count штрихов');
        } else if (type == 'link' && ((b['url'] as String?) ?? '').isNotEmpty) {
          kind = 'link';
          final tStr = (b['title'] as String?)?.trim() ?? '';
          final url = (b['url'] as String?) ?? '';
          title = tStr.isNotEmpty ? tStr : url;
          subtitle = (b['host'] as String?)?.trim().isNotEmpty == true
              ? b['host'] as String
              : url;
        }
        if (kind == null) continue;
        if (category != 'all') {
          if (category == 'docs') {
            if (kind != 'pdf' && kind != 'file') continue;
          } else if (kind != category) {
            continue;
          }
        }
        if (q.isNotEmpty) {
          final hay = '$title $subtitle ${n.effectiveTitle}'.toLowerCase();
          if (!hay.contains(q)) continue;
        }
        items.add(
          AttachmentCatalogItem(
            id: '${n.id}:${b['id']}',
            note: n,
            block: b,
            kind: kind,
            title: title,
            subtitle: subtitle,
            sizeBytes: sizeBytes,
            updatedAt: n.updated,
          ),
        );
      }
    }
    items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return items;
  }

  /// Writes binary attachment payloads to managed storage and strips raw base64
  /// from the SQLite JSON record for unprotected notes.
  Future<Map<String, dynamic>> _prepareRecordForStorage(
    Note note,
    Map<String, dynamic> record,
    List<String> createdFiles,
  ) async {
    if (note.locked || note.purged) return record;
    final storedBlocks = <Map<String, dynamic>>[];
    final keepIds = <String>{};
    final owned = (await db.query(
      'SELECT id FROM attachments '
      'WHERE note_id=${NoteDatabase.quote(note.id)}',
    )).toSet();
    for (final raw in (record['blocks'] as List? ?? [])) {
      final b = Map<String, dynamic>.from(raw as Map);
      if (b['type'] == 'file') {
        final data = b['data'] as String?;
        if (data != null) {
          final existingId = b['attachmentId'] as String?;
          final cached = existingId != null && owned.contains(existingId)
              ? _savedFileCache[existingId]
              : null;
          if (cached != null && identical(cached.data, data)) {
            keepIds.add(existingId!);
            b['attachmentId'] = existingId;
            b['relPath'] = cached.relPath;
            b['size'] = cached.size;
            b['sha256'] = cached.sha256;
            b['mime'] = cached.mime;
            b.remove('data');
          } else {
            final meta = await attachments.saveBase64(
              noteId: note.id,
              name: (b['name'] as String?) ?? 'attachment',
              base64Data: data,
              existingId: owned.contains(existingId) ? existingId : null,
            );
            if (!owned.contains(meta.id)) createdFiles.add(meta.relPath);
            await db.execute(
              'INSERT OR REPLACE INTO attachments '
              '(id, note_id, name, mime, size_bytes, rel_path, sha256, created_at) VALUES ('
              '${NoteDatabase.quote(meta.id)}, '
              '${NoteDatabase.quote(meta.noteId)}, '
              '${NoteDatabase.quote(meta.name)}, '
              '${NoteDatabase.quote(meta.mime)}, '
              '${meta.sizeBytes}, '
              '${NoteDatabase.quote(meta.relPath)}, '
              '${NoteDatabase.quote(meta.sha256Hex)}, '
              '${meta.createdAt})',
            );
            _savedFileCache[meta.id] = (
              data: data,
              relPath: meta.relPath,
              size: meta.sizeBytes,
              sha256: meta.sha256Hex,
              mime: meta.mime,
            );
            keepIds.add(meta.id);
            b['attachmentId'] = meta.id;
            b['relPath'] = meta.relPath;
            b['size'] = meta.sizeBytes;
            b['sha256'] = meta.sha256Hex;
            b['mime'] = meta.mime;
            b.remove('data');
          }
        } else if (owned.contains(b['attachmentId'])) {
          keepIds.add(b['attachmentId'] as String);
        } else {
          throw const FormatException('Missing attachment content.');
        }
      }
      storedBlocks.add(b);
    }
    // Remove attachment files that were deleted from this note.
    final existingRows = await db.query(
      'SELECT id || "|" || rel_path FROM attachments WHERE note_id=${NoteDatabase.quote(note.id)}',
    );
    for (final row in existingRows) {
      final sep = row.indexOf('|');
      if (sep <= 0) continue;
      final id = row.substring(0, sep);
      final rel = row.substring(sep + 1);
      if (!keepIds.contains(id)) {
        _savedFileCache.remove(id);
        await db.execute(
          'INSERT OR IGNORE INTO attachment_cleanup VALUES '
          '(${NoteDatabase.quote(rel)})',
        );
        await db.execute(
          'DELETE FROM attachments WHERE id=${NoteDatabase.quote(id)}',
        );
      }
    }
    return {...record, 'blocks': storedBlocks};
  }

  void _applyCommittedFiles(Note note, Map<String, dynamic> record) {
    for (final b in (record['blocks'] as List).cast<Map>()) {
      if (b['type'] != 'file') continue;
      final live = note.blocks.where((x) => x['id'] == b['id']).firstOrNull;
      if (live != null) {
        for (final k in ['attachmentId', 'relPath', 'size', 'sha256', 'mime']) {
          live[k] = b[k];
        }
      }
    }
  }

  Future<void> _attachmentTransaction(
    Future<void> Function(List<String>) write,
  ) async {
    final created = <String>[];
    await db.execute('BEGIN IMMEDIATE');
    try {
      await write(created);
      await db.execute('COMMIT');
    } catch (_) {
      try {
        await db.execute('ROLLBACK');
      } catch (_) {}
      for (final rel in created) {
        try {
          await attachments.deleteFile(rel);
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _finishAttachmentCleanup({
    bool sweepUnreferenced = false,
  }) async {
    await db.execute('BEGIN IMMEDIATE');
    try {
      final committed = (await db.query(
        'SELECT rel_path FROM attachments',
      )).toSet();
      for (final rel in await db.query(
        'SELECT rel_path FROM attachment_cleanup',
      )) {
        if (!committed.contains(rel)) {
          await attachments.deleteFile(rel);
        }
        await db.execute(
          'DELETE FROM attachment_cleanup WHERE '
          'rel_path=${NoteDatabase.quote(rel)}',
        );
      }
      if (sweepUnreferenced) {
        await attachments.deleteUnreferenced(committed);
      }
      await db.execute('COMMIT');
    } catch (_) {
      try {
        await db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _removeStoredAttachmentsForNote(String noteId) async {
    final rows = await db.query(
      'SELECT id || "|" || rel_path FROM attachments WHERE note_id=${NoteDatabase.quote(noteId)}',
    );
    for (final row in rows) {
      final sep = row.indexOf('|');
      if (sep <= 0) continue;
      _savedFileCache.remove(row.substring(0, sep));
      final rel = row.substring(sep + 1);
      await db.execute(
        'INSERT OR IGNORE INTO attachment_cleanup VALUES '
        '(${NoteDatabase.quote(rel)})',
      );
    }
    await db.execute(
      'DELETE FROM attachments WHERE note_id=${NoteDatabase.quote(noteId)}',
    );
  }

  static dynamic _cloneJson(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries) e.key.toString(): _cloneJson(e.value),
      };
    }
    if (value is List) {
      return [for (final item in value) _cloneJson(item)];
    }
    return value;
  }

  Future<void> _enqueue(
    Future<void> Function() action, {
    bool affectSaveState = true,
  }) {
    saving = true;
    _pendingSaves++;
    if (!saveFailed) status = '';
    notifyListeners();
    final result = _queue.then((_) => action());
    _queue = result
        .catchError((Object e) {
          if (affectSaveState) {
            saveFailed = true;
            status = e.toString();
          }
        })
        .whenComplete(() {
          saving = --_pendingSaves > 0;
          notifyListeners();
        });
    return result;
  }

  Future<void> flush() {
    _queueOpenedHistory();
    return _queue;
  }

  Future<void> saveCollaborationState(String key, String payload) =>
      _enqueue(() => db.setting(key, payload), affectSaveState: false);

  void changed(Note note) {
    _linkTargets[note] = null;
    note.updated = DateTime.now().millisecondsSinceEpoch;
    // Snapshot structurally without re-encoding huge base64 payloads on every keystroke.
    final encrypt = note.locked && unlocked.contains(note.id);
    final snapshot = encrypt ? jsonEncode(note.content()) : null;
    final record = _cloneJson(note.json()) as Map<String, dynamic>;
    final alreadyQueued = _coalescedSaves.containsKey(note.id);
    _coalescedSaves[note.id] = (
      snapshot: snapshot,
      record: record,
      encrypt: encrypt,
      note: note,
    );
    if (alreadyQueued) {
      _scheduleEditSync();
      notifyListeners();
      return;
    }
    _scheduleEditSync();
    _enqueue(() async {
      final pending = _coalescedSaves.remove(note.id);
      if (pending == null) return;
      final target = pending.note;
      Map<String, dynamic> toWrite = pending.record;
      try {
        if (pending.encrypt ||
            (target.locked && pending.record['locked'] == false)) {
          toWrite = {
            ...pending.record,
            'locked': true,
            'title': '',
            'tags': '',
            'blocks': [],
          };
          final plain = pending.snapshot ?? jsonEncode(target.content());
          toWrite['cipher'] = target.cipher = await Native.protect(plain);
          await db.put(target.id, 'note', toWrite);
        } else if (!target.locked && !target.purged) {
          await _attachmentTransaction((created) async {
            toWrite = await _prepareRecordForStorage(
              target,
              pending.record,
              created,
            );
            await db.put(target.id, 'note', toWrite);
          });
          _applyCommittedFiles(target, toWrite);
          await _finishAttachmentCleanup();
        } else {
          await db.put(target.id, 'note', toWrite);
        }
        _failedNoteIds.remove(target.id);
        if (_failedNoteIds.isEmpty && saveFailed) {
          saveFailed = false;
          status = '';
        }
      } catch (_) {
        _failedNoteIds.add(target.id);
        rethrow;
      }
      try {
        await Native.notifyChanged(
          noteId: target.id,
          widgetAllow: Platform.isAndroid ? widgetNote(target.id) != null : null,
        );
      } catch (_) {}
    });
  }

  void markOpened(Note note) {
    if (note.purged || note.deleted != null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    note.openedAt = now;
    lastOpenedNoteId = note.id;
    if (dataDirectory.isEmpty) return;
    _pendingOpened[note] = now;
    _openedTimer ??= Timer(
      const Duration(milliseconds: 220),
      _queueOpenedHistory,
    );
  }

  void _queueOpenedHistory() {
    _openedTimer?.cancel();
    _openedTimer = null;
    if (_pendingOpened.isEmpty) return;
    final opened = Map.of(_pendingOpened);
    _pendingOpened.clear();
    final lastId = lastOpenedNoteId;
    // History is best-effort metadata; it shouldn't cause a saving indicator
    // or rebuild the workspace on every note click.
    _queue = _queue
        .then((_) async {
          final values = [
            for (final entry in opened.entries)
              if (!entry.key.purged)
                '(${NoteDatabase.quote(entry.key.id)}, ${entry.value})',
          ];
          if (values.isNotEmpty) {
            await db.execute(
              'INSERT OR REPLACE INTO recent_notes (note_id, opened_at) '
              'VALUES ${values.join(', ')}',
            );
          }
          if (lastId != null) await db.setting('lastOpenedNoteId', lastId);
        })
        .catchError((Object _) {});
  }

  /// Resolves the last opened active note (used for startup restore & Android left-swipe).
  Note? resolveLastOpenedNote() {
    if (lastOpenedNoteId != null) {
      final exact = notes
          .where((n) => n.id == lastOpenedNoteId && !n.purged && n.deleted == null)
          .firstOrNull;
      if (exact != null) return exact;
    }
    final active = notes.where((n) => !n.purged && n.deleted == null).toList();
    if (active.isEmpty) return null;
    active.sort((a, b) => (b.openedAt ?? b.updated).compareTo(a.openedAt ?? a.updated));
    return active.first;
  }

  void _loadCustomDictionary(String? raw) {
    if (raw == null || raw.isEmpty) {
      customDictionary = [];
      return;
    }
    try {
      customDictionary = (jsonDecode(raw) as List).whereType<String>().toList()
        ..sort();
    } catch (_) {
      customDictionary = [];
    }
  }

  Future<void> addDictionaryWord(String word) async {
    final clean = word.trim();
    if (clean.isEmpty) return;
    if (!customDictionary.any((w) => w.toLowerCase() == clean.toLowerCase())) {
      customDictionary.add(clean);
      customDictionary.sort();
      await db.setting('customDictionary', jsonEncode(customDictionary));
      notifyListeners();
    }
  }

  Future<void> removeDictionaryWord(String word) async {
    customDictionary.removeWhere((w) => w.toLowerCase() == word.toLowerCase());
    await db.setting('customDictionary', jsonEncode(customDictionary));
    notifyListeners();
  }

  void _loadViewSorts(String? raw) {
    viewSorts.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final map = Map<String, dynamic>.from(jsonDecode(raw));
      for (final entry in map.entries) {
        final v = Map<String, dynamic>.from(entry.value as Map);
        final by = v['by'] as String?;
        final asc = v['asc'] as bool?;
        if (by != null && asc != null) {
          viewSorts[entry.key] = (by: by, asc: asc);
        }
      }
    } catch (_) {}
  }

  void _loadViewGroups(String? raw) {
    viewGroups.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final map = Map<String, dynamic>.from(jsonDecode(raw));
      for (final entry in map.entries) {
        final g = entry.value as String?;
        if (g != null && validGroupingModes.contains(g)) {
          viewGroups[entry.key] = g;
        }
      }
    } catch (_) {}
  }

  /// Reloads notes, folders, and UI settings saved by another Folio window.
  Future<void> reloadFromDisk({String? activeNoteId}) async {
    _noteSearchIndex.clear();
    try {
      final dbNotes = await compute(_restoreNotes, await db.query(
        "SELECT payload FROM records WHERE kind='note'",
      ));
      final dbFolders = (await db.query(
        "SELECT payload FROM records WHERE kind='folder'",
      )).map((s) => Folder.from(jsonDecode(s))).toList();

      final notePositions = {for (final (i, note) in notes.indexed) note.id: i};
      for (final incoming in dbNotes) {
        final idx = notePositions[incoming.id];
        if (idx == null) {
          notes.add(incoming);
        } else {
          final local = notes[idx];
          if (incoming.updated > local.updated) {
            if (local.locked &&
                unlocked.contains(local.id) &&
                incoming.locked &&
                incoming.cipher == local.cipher) {
              local.pinned = incoming.pinned;
              local.folder = incoming.folder;
              local.deleted = incoming.deleted;
              local.purged = incoming.purged;
              local.updated = incoming.updated;
            } else {
              notes[idx] = incoming;
              if (incoming.id == activeNoteId) {
                await _hydrateAttachments(incoming, maxInlineBytes: 65536);
              }
              if (incoming.locked) unlocked.remove(incoming.id);
            }
          }
        }
      }
      for (final incoming in dbFolders) {
        final idx = folders.indexWhere((x) => x.id == incoming.id);
        if (idx < 0) {
          folders.add(incoming);
        } else if (incoming.updated > folders[idx].updated) {
          folders[idx] = incoming;
        }
      }
      language = await db.getSetting('language') ?? language;
      theme = await db.getSetting('theme') ?? theme;
      _loadAccent(await db.getSetting('accent') ?? accent, await db.getSetting('customAccentHex'));
      sort = await db.getSetting('sort') ?? sort;
      sortAsc = (await db.getSetting('sortAsc') ?? '$sortAsc') == 'true';
      _loadViewSorts(await db.getSetting('viewSorts'));
      _loadViewGroups(await db.getSetting('viewGroups'));
      notifyListeners();
    } catch (_) {
      // Ignore transient cross-window reload errors.
    }
  }

  Note create([String folder = 'notes', String? source]) =>
      _createNote(folder, source: source);

  /// Save a complete foreground voice capture as one ordinary note. The
  /// attachment and record share the existing serialized SQLite transaction;
  /// neither the UI nor the sync snapshot can see an empty or half-saved note.
  Future<Note?> createVoiceNote(String folder, String data, int durationMs) async {
    if (durationMs <= 0 || durationMs > 20 * 60 * 1000 ||
        data.isEmpty || data.length > 35 * 1024 * 1024 ||
        !_voiceFolderWritable(folder) || _applyingRemoteMerge) return null;
    try {
      final bytes = base64Decode(data);
      if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) return null;
    } on FormatException {
      return null;
    }
    Note? result;
    // An unsuccessful new creation is not a dirty existing note: let the
    // caller report the failure without leaving a permanent saveFailed flag.
    await _enqueue(() async {
      if (!_voiceFolderWritable(folder) || _applyingRemoteMerge) return;
      final now = DateTime.now();
      final title = t('Voice note', 'Голосовая заметка');
      final timestamp = now.toIso8601String().substring(0, 19)
          .replaceAll('T', ' ').replaceAll(':', '-');
      final note = Note(
        id: uid(),
        folder: folder,
        title: title,
        source: switch (folder) {
          SystemFolders.quickNotes => 'quick',
          SystemFolders.imported => 'imported',
          SystemFolders.callRecordings => 'call_recording',
          _ => null,
        },
        created: now.millisecondsSinceEpoch,
        updated: now.millisecondsSinceEpoch,
        blocks: [
          {'id': uid(), 'type': 'file', 'name': '$title $timestamp.m4a',
            'data': data, 'voiceDurationMs': durationMs, 'voiceCapture': true},
          {'id': uid(), 'type': 'text', 'text': '', 'marks': <dynamic>[]},
        ],
      );
      Map<String, dynamic>? stored;
      final stagedFiles = <String>[];
      try {
        await _attachmentTransaction((created) async {
          // Check persisted ancestry too: another desktop window may have
          // removed the destination while this window still displays it.
          if (!await _voiceFolderPersisted(folder)) return;
          late Map<String, dynamic> prepared;
          try {
            prepared = await _prepareRecordForStorage(note, note.json(), created);
          } finally {
            stagedFiles.addAll(created);
          }
          if (!await _voiceFolderPersisted(folder)) {
            throw StateError(t('The folder is no longer available.',
                'Папка больше недоступна.'));
          }
          await db.execute('INSERT INTO records VALUES ('
              '${NoteDatabase.quote(note.id)},${NoteDatabase.quote('note')},'
              '${NoteDatabase.quote(jsonEncode(prepared))})');
          if (!_voiceFolderWritable(folder)) {
            throw StateError(t('The folder is no longer available.',
                'Папка больше недоступна.'));
          }
          stored = prepared;
        });
      } catch (_) {
        _savedFileCache.removeWhere((_, file) => stagedFiles.contains(file.relPath));
        rethrow;
      }
      if (stored == null) return;
      _applyCommittedFiles(note, stored!);
      notes.add(note);
      _noteSearchIndex.clear();
      result = note;
      notifyListeners();
      _scheduleEditSync();
      try {
        await Native.notifyChanged(noteId: note.id,
          widgetAllow: Platform.isAndroid ? widgetNote(note.id) != null : null);
      } catch (_) {}
    }, affectSaveState: false);
    return result;
  }

  /// Commit a transcription result against the original voice capture only.
  /// The audio is never replaced, and a completed capture is never inserted
  /// twice (even if the user later deletes its transcript text).
  bool insertVoiceTranscript(Note note, String audioBlockId, String transcript) {
    final text = transcript.trim();
    if (text.isEmpty || text.length > 200000 || audioBlockId.isEmpty ||
        saveFailed || _applyingRemoteMerge || !identical(widgetNote(note.id), note)) {
      return false;
    }
    final blocks = note.blocks;
    final matches = blocks.where((b) => b['id'] == audioBlockId).toList();
    if (matches.length != 1) return false;
    final audio = matches.single;
    if (audio['type'] != 'file' || audio['voiceCapture'] != true ||
        audio['voiceTranscriptBlockId'] != null) return false;
    final id = uid();
    blocks.insert(blocks.indexOf(audio), {
      'id': id, 'type': 'text', 'text': text, 'marks': <dynamic>[],
    });
    audio['voiceTranscriptBlockId'] = id;
    changed(note);
    return true;
  }

  bool _voiceFolderWritable(String folder) {
    final seen = <String>{};
    String? id = folder;
    while (id != null && !SystemFolders.writableSystemFolders.contains(id)) {
      if (!seen.add(id)) return false;
      final current = folders.where((f) => f.id == id && !f.removed && f.rule == null).firstOrNull;
      if (current == null) return false;
      id = current.parent;
    }
    return true;
  }

  Future<bool> _voiceFolderPersisted(String folder) async {
    final seen = <String>{};
    String? id = folder;
    while (id != null && !SystemFolders.writableSystemFolders.contains(id)) {
      if (!seen.add(id)) return false;
      final rows = await db.query("SELECT payload FROM records WHERE kind='folder' AND "
          'id=${NoteDatabase.quote(id)}');
      if (rows.length != 1) return false;
      final current = Folder.from(jsonDecode(rows.single) as Map<String, dynamic>);
      if (current.removed || current.rule != null) return false;
      id = current.parent;
    }
    return _voiceFolderWritable(folder);
  }

  /// A widget never writes the database itself. Resolve the current live
  /// object and compare the checkbox state from the rendered revision.
  final Set<String> _widgetInvalidating = {};

  Note? widgetNote(String id) {
    final note = notes.where((n) => n.id == id).firstOrNull;
    if (_widgetInvalidating.contains(id) ||
        note == null || !_isLinkable(note) || note.cipher.isNotEmpty) {
      return null;
    }
    String? folder = note.folder;
    final visited = <String>{};
    while (folder != null && !SystemFolders.writableSystemFolders.contains(folder)) {
      if (!visited.add(folder)) return null;
      final current = folders.where(
        (f) => f.id == folder && !f.removed && f.rule == null,
      ).firstOrNull;
      if (current == null) return null;
      folder = current.parent;
    }
    return note;
  }

  /// Synchronous validation and mutation on the single UI isolate, followed
  /// by the ordinary coalesced save/sync queue. Never replace a stale note.
  bool toggleWidgetCheck(
    String noteId,
    String blockId,
    bool expected, {
    void Function(Map<String, dynamic> block, bool value)? editorToggle,
  }) {
    final note = widgetNote(noteId);
    if (note == null || blockId.isEmpty || saveFailed || _applyingRemoteMerge) {
      return false;
    }
    final blocks = note.blocks;
    final matches = blocks.where((b) => b['id'] == blockId).toList();
    if (matches.length != 1) return false;
    final block = matches.single;
    if (block['type'] != 'check' || (block['done'] == true) != expected) {
      return false;
    }
    if (editorToggle != null) {
      editorToggle(block, !expected);
    } else {
      block['done'] = !expected;
      if (autoSortChecklists) {
        ChecklistUtils.sortContiguousRun(blocks, blocks.indexOf(block));
      }
      changed(note);
    }
    return true;
  }

  bool _isLinkable(Note note) =>
      !note.locked && !note.purged && note.deleted == null;

  Note? findLinkableNoteByTitle(String title) {
    final key = title.trim().toLowerCase();
    if (key.isEmpty) return null;
    return notes.where((note) =>
      _isLinkable(note) && note.effectiveTitle.toLowerCase() == key,
    ).firstOrNull;
  }

  /// Create in the source note's ordinary folder, without opening the new note.
  Note? resolveNewNoteLink(Note source, String title) {
    final name = title.trim();
    if (name.isEmpty || !_isLinkable(source)) return null;
    final existing = findLinkableNoteByTitle(name);
    if (existing != null) return existing;
    final inFolder = folders.any((f) =>
      f.id == source.folder && !f.removed && f.rule == null,
    );
    return _createNote(
      inFolder ? source.folder : SystemFolders.notes,
      title: name,
      opened: false,
    );
  }

  List<Note> backlinksTo(Note target) {
    if (!_isLinkable(target)) return const [];
    final backlinks = <Note>[];
    for (final note in notes) {
      if (note.id == target.id || !_isLinkable(note)) continue;
      var cached = _linkTargets[note];
      if (cached == null || cached.updated != note.updated) {
        cached = (
          updated: note.updated,
          ids: LinkUtils.internalTargetIds(note),
        );
        _linkTargets[note] = cached;
      }
      if (cached.ids.contains(target.id)) backlinks.add(note);
    }
    return backlinks..sort((a, b) {
      final byTitle = a.effectiveTitle.toLowerCase()
          .compareTo(b.effectiveTitle.toLowerCase());
      return byTitle != 0 ? byTitle : a.id.compareTo(b.id);
    });
  }

  /// Keep one compact group per source while exposing each genuine reference.
  /// The ID cache narrows the scan; previews are derived from current bodies.
  List<({Note source, List<BacklinkOccurrence> occurrences})> backlinkGroupsTo(Note target) {
    final groups = <({Note source, List<BacklinkOccurrence> occurrences})>[];
    for (final source in backlinksTo(target)) {
      final occurrences = LinkUtils.backlinkOccurrences(source, target);
      if (occurrences.isNotEmpty) groups.add((source: source, occurrences: occurrences));
    }
    return groups;
  }

  Note _createNote(
    String folder, {
    String? source,
    String title = '',
    bool opened = true,
  }) {
    final inferredSource =
        source ??
        switch (folder) {
          SystemFolders.quickNotes => 'quick',
          SystemFolders.imported => 'imported',
          SystemFolders.callRecordings => 'call_recording',
          _ => null,
        };
    final now = DateTime.now().millisecondsSinceEpoch;
    final n = Note(
      id: uid(),
      folder: folder,
      source: inferredSource,
      title: title,
      created: now,
      updated: now,
      openedAt: opened ? now : null,
    );
    notes.add(n);
    changed(n);
    if (opened) markOpened(n);
    return n;
  }

  Note copyNote(
    Note source, {
    required String targetFolder,
    bool appendCopySuffix = false,
  }) {
    if (source.locked) {
      throw StateError(
        t(
          'Remove protection before copying or duplicating.',
          'Снимите защиту перед копированием или дублированием.',
        ),
      );
    }
    final clonedBlocks = <Map<String, dynamic>>[];
    for (final b in source.blocks) {
      final clone = Map<String, dynamic>.from(jsonDecode(jsonEncode(b)));
      clone['id'] = uid();
      if (clone['type'] == 'file') {
        clone.remove('attachmentId');
        clone.remove('relPath');
      }
      clonedBlocks.add(clone);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final baseTitle = source.title.isNotEmpty
        ? source.title
        : source.effectiveTitle;
    final copy = Note(
      id: uid(),
      folder: targetFolder,
      title: appendCopySuffix && baseTitle.isNotEmpty
          ? '$baseTitle (${t('copy', 'копия')})'
          : source.title,
      tags: source.tags,
      source: source.source,
      pinned: false,
      created: now,
      updated: now,
      openedAt: now,
      blocks: clonedBlocks,
    );
    notes.add(copy);
    changed(copy);
    return copy;
  }

  Note duplicateNote(Note source) =>
      copyNote(source, targetFolder: source.folder, appendCopySuffix: true);

  void bulkPin(Iterable<Note> items, bool pinned) {
    for (final n in items) {
      if (n.deleted == null && !n.purged && n.pinned != pinned) {
        n.pinned = pinned;
        changed(n);
      }
    }
  }

  void bulkMove(Iterable<Note> items, String targetFolder) {
    for (final n in items) {
      if (n.deleted == null && !n.purged && n.folder != targetFolder) {
        n.folder = targetFolder;
        changed(n);
      }
    }
  }

  List<Note> bulkCopy(Iterable<Note> items, String targetFolder) {
    final copies = <Note>[];
    for (final n in items) {
      if (n.deleted == null && !n.purged && !n.locked) {
        copies.add(copyNote(n, targetFolder: targetFolder));
      }
    }
    return copies;
  }

  void bulkTrash(Iterable<Note> items) {
    for (final n in items) {
      if (n.deleted == null && !n.purged) {
        trash(n);
      }
    }
  }

  void bulkRestore(Iterable<Note> items) {
    for (final n in items) {
      if (n.deleted != null && !n.purged) {
        restore(n);
      }
    }
  }

  Future<void> bulkPurge(Iterable<Note> items) async {
    for (final n in items.toList()) {
      if (!n.purged) {
        await purge(n);
      }
    }
  }

  List<Folder> childFolders(String? parentId) {
    final list = folders
        .where((f) => f.parent == parentId && !f.removed)
        .toList();
    list.sort((a, b) {
      if (a.id == 'notes' && b.id != 'notes') return -1;
      if (b.id == 'notes' && a.id != 'notes') return 1;
      final ord = a.order.compareTo(b.order);
      if (ord != 0) return ord;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  bool isDescendantFolder(String candidateId, String ancestorId) {
    String? cur = candidateId;
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      if (cur == ancestorId) return true;
      cur = folders.where((f) => f.id == cur).firstOrNull?.parent;
    }
    return false;
  }

  Future<bool> moveFolder(Folder folder, {String? newParentId}) async {
    if (folder.id == 'notes' || folder.rule != null) return false;
    if (newParentId == folder.id) return false;
    if (newParentId != null && isDescendantFolder(newParentId, folder.id)) {
      return false;
    }
    if (newParentId != null) {
      final target = folders
          .where((f) => f.id == newParentId && !f.removed && f.rule == null)
          .firstOrNull;
      if (target == null) return false;
    }
    folder.parent = newParentId;
    final siblings = childFolders(
      newParentId,
    ).where((f) => f.id != folder.id).toList();
    folder.order = siblings.isEmpty
        ? 1
        : (siblings.map((f) => f.order).reduce((a, b) => a > b ? a : b) + 1);
    await folderSave(folder);
    return true;
  }

  /// Moves [folder] to [parentId] at sibling index [targetIndex] (0-based among
  /// non-system siblings) and persists contiguous order indices.
  Future<bool> moveFolderToPosition(
    Folder folder, {
    required String? parentId,
    required int targetIndex,
  }) async {
    if (folder.id == SystemFolders.notes || folder.removed) return false;
    if (folder.rule != null && parentId != null) return false;
    if (parentId == folder.id) return false;
    if (parentId != null && isDescendantFolder(parentId, folder.id)) {
      return false;
    }
    if (parentId != null) {
      final target = folders
          .where((f) => f.id == parentId && !f.removed && f.rule == null)
          .firstOrNull;
      if (target == null) return false;
    }
    final siblings = childFolders(
      parentId,
    ).where((f) => f.id != 'notes').toList();
    final oldIdx = siblings.indexWhere((f) => f.id == folder.id);
    int insertAt = targetIndex;
    if (oldIdx >= 0) {
      if (oldIdx == targetIndex || oldIdx + 1 == targetIndex) return false;
      siblings.removeAt(oldIdx);
      if (oldIdx < insertAt) insertAt--;
    } else {
      folder.parent = parentId;
    }
    insertAt = insertAt.clamp(0, siblings.length);
    siblings.insert(insertAt, folder);
    for (int i = 0; i < siblings.length; i++) {
      siblings[i].order = i + 1;
      await folderSave(siblings[i]);
    }
    return true;
  }

  Future<void> folderSave(Folder folder) async {
    folder.updated = DateTime.now().millisecondsSinceEpoch;
    await db.put(folder.id, 'folder', folder.json());
    await Native.notifyChanged();
    _scheduleEditSync();
    notifyListeners();
  }

  Future<void> removeFolder(Folder folder) async {
    final ids = <String>{folder.id};
    bool added = true;
    while (added) {
      added = false;
      for (final f in folders) {
        if (ids.contains(f.parent) && ids.add(f.id)) added = true;
      }
    }
    for (final f in folders.where((f) => ids.contains(f.id))) {
      f.removed = true;
      await folderSave(f);
    }
    for (final n in notes.where((n) => ids.contains(n.folder))) {
      n.folder = 'notes';
      changed(n);
    }
    notifyListeners();
  }

  /// Creates a new smart folder with structured AND/OR [rule].
  Future<Folder> createSmartFolder(String name, SmartFolderRule rule) async {
    final f = Folder(
      id: uid(),
      name: name.trim(),
      parent: null,
      rule: rule.encode(),
    );
    folders.add(f);
    await folderSave(f);
    return f;
  }

  /// Updates an existing smart folder's name and/or rule criteria.
  Future<void> updateSmartFolder(
    Folder folder, {
    String? name,
    SmartFolderRule? rule,
  }) async {
    if (name != null && name.trim().isNotEmpty) {
      folder.name = name.trim();
    }
    if (rule != null) {
      folder.rule = rule.encode();
    }
    await folderSave(folder);
  }

  /// Converts a regular folder into a smart folder without losing its notes:
  /// tags every note inside the folder (and subfolders) with `#<folder-slug>`,
  /// moves those notes safely to the main `Notes` folder, and converts the
  /// folder into a virtual smart folder matching that tag (or [customRule]).
  Future<Folder> convertFolderToSmart(
    Folder folder, {
    SmartFolderRule? customRule,
  }) async {
    if (folder.id == SystemFolders.notes) {
      throw StateError('The default Notes folder cannot be converted.');
    }
    final slug = TagUtils.slugForFolderName(folder.name);
    final ids = <String>{folder.id};
    bool added = true;
    while (added) {
      added = false;
      for (final f in folders) {
        if (!f.removed && ids.contains(f.parent) && ids.add(f.id)) {
          added = true;
        }
      }
    }
    final effectiveRule =
        customRule ??
        SmartFolderRule(
          match: SmartMatchMode.all,
          conditions: [
            SmartCondition(type: SmartConditionType.tag, value: slug),
          ],
        );
    // Determine tags / flags / destination folder implied by the rule so
    // existing notes in the converted folder are picked up instead of lost.
    final requiredTags = <String>[];
    bool requirePinned = false;
    String destinationFolder = SystemFolders.notes;
    for (final cond in effectiveRule.conditions) {
      if (cond.negate) continue;
      if (cond.type == SmartConditionType.tag) {
        final v = (cond.value ?? '').trim();
        if (v.isNotEmpty && v != '*') {
          final norm = TagUtils.normalize(v);
          if (norm.isNotEmpty && !requiredTags.contains(norm)) {
            requiredTags.add(norm);
          }
        }
      } else if (cond.type == SmartConditionType.pinned &&
          effectiveRule.match == SmartMatchMode.all) {
        requirePinned = true;
      } else if (cond.type == SmartConditionType.folder &&
          cond.value != null &&
          cond.value != SystemFolders.all &&
          !ids.contains(cond.value)) {
        destinationFolder = cond.value!;
      }
    }
    for (final n in notes.where((n) => !n.purged && ids.contains(n.folder))) {
      if (!n.locked) {
        final existing = n.tagSet;
        for (final tag in requiredTags) {
          if (!existing.contains(tag)) {
            n.tags = n.tags.trim().isEmpty ? tag : '${n.tags.trim()} $tag';
          }
        }
        if (requirePinned) n.pinned = true;
      }
      n.folder = destinationFolder;
      changed(n);
    }
    // Remove child regular folders (their notes were moved safely above).
    for (final sub in folders.where(
      (f) => f.id != folder.id && ids.contains(f.id),
    )) {
      sub.removed = true;
      await folderSave(sub);
    }
    folder.parent = null;
    folder.rule = effectiveRule.encode();
    await folderSave(folder);
    return folder;
  }

  /// Edits all inline tag sources without shifting an unrelated rich-text
  /// selection. The table stores styling per cell, so only its strings change.
  bool _rewriteNoteTagText(
    Note note,
    Map<String, String> replacements, {
    bool plain = false,
  }) {
    final title = TagUtils.rewriteInline(
      note.title,
      replacements,
      plain: plain,
    );
    bool modified = title.changed;
    if (title.changed) note.title = title.text;
    for (final block in note.blocks) {
      final rawText = block['text'];
      if (TagUtils.isTagTextBlock(block) && rawText is String) {
        final edit = TagUtils.rewriteInline(
          rawText,
          replacements,
          plain: plain,
        );
        if (!edit.changed) continue;
        block['text'] = edit.text;
        final marks = block['marks'];
        if (marks is List) block['marks'] = edit.remapMarks(marks);
        modified = true;
        continue;
      }

      List<dynamic>? nextRows;
      for (final row in TagUtils.tableTagRows(block)) {
        List<dynamic>? nextCells;
        for (var i = 0; i < row.cells.length; i++) {
          final cell = row.cells[i];
          if (cell is! String) continue;
          final edit = TagUtils.rewriteInline(cell, replacements, plain: plain);
          if (!edit.changed) continue;
          nextCells ??= List<dynamic>.of(row.cells);
          nextCells[i] = edit.text;
        }
        if (nextCells != null) {
          nextRows ??= List<dynamic>.of(block['cells'] as List);
          nextRows[row.index] = nextCells;
        }
      }
      if (nextRows != null) {
        block['cells'] = nextRows;
        modified = true;
      }
    }
    return modified;
  }

  /// Renames or merges [oldTag] into [newTag] across all unprotected notes and
  /// smart folder rules. Returns the number of modified notes.
  Future<int> renameTag(String oldTag, String newTag) async {
    final oldNorm = TagUtils.normalize(oldTag);
    final newNorm = TagUtils.normalize(newTag);
    if (oldNorm.isEmpty || newNorm.isEmpty || oldNorm == newNorm) return 0;
    final replacements = {oldNorm: newNorm};
    int touched = 0;
    for (final n in notes.where((n) => !n.purged && !n.locked)) {
      if (!n.tagSet.contains(oldNorm)) continue;
      final nextTags = TagUtils.rewriteMetadata(n.tags, replacements);
      final textChanged = _rewriteNoteTagText(n, replacements);
      if (textChanged || nextTags != n.tags) {
        n.tags = nextTags;
        touched++;
        changed(n);
      }
    }
    for (final f in folders.where((f) => !f.removed && f.rule != null)) {
      final parsed = SmartFolderRule.parse(f.rule);
      final updated = parsed.renameTag(oldNorm, newNorm);
      final encoded = updated.encode();
      if (encoded != f.rule) {
        f.rule = encoded;
        await folderSave(f);
      }
    }
    await flush();
    notifyListeners();
    return touched;
  }

  /// Merges [sourceTag] into [targetTag] (alias of [renameTag] with deduplication).
  Future<int> mergeTags(String sourceTag, String targetTag) =>
      renameTag(sourceTag, targetTag);

  /// Deletes [tag] from all unprotected notes. Returns number of modified notes.
  Future<int> deleteTag(String tag) => deleteTags([tag]);

  /// Bulk-deletes multiple tags across all unprotected notes.
  Future<int> deleteTags(Iterable<String> tagsToDelete) async {
    final replacements = {
      for (final tag in tagsToDelete.map(TagUtils.normalize))
        if (tag.isNotEmpty) tag: '',
    };
    if (replacements.isEmpty) return 0;
    int touched = 0;
    for (final n in notes.where((n) => !n.purged && !n.locked)) {
      if (!n.tagSet.any(replacements.containsKey)) continue;
      final nextTags = TagUtils.rewriteMetadata(n.tags, replacements);
      final textChanged = _rewriteNoteTagText(n, replacements);
      if (textChanged || nextTags != n.tags) {
        n.tags = nextTags;
        touched++;
        changed(n);
      }
    }
    await flush();
    notifyListeners();
    return touched;
  }

  /// Converts a tag into ordinary text in all unprotected notes (or [onlyNote]).
  Future<int> convertTagToPlainText(String tag, {Note? onlyNote}) async {
    final norm = TagUtils.normalize(tag);
    if (norm.isEmpty) return 0;
    final replacements = {norm: ''};
    final targets = onlyNote == null ? notes : [onlyNote];
    int touched = 0;
    for (final n in targets) {
      if (n.purged || n.locked || !n.tagSet.contains(norm)) continue;
      final convertedInline = _rewriteNoteTagText(n, replacements, plain: true);
      final nextTags = TagUtils.rewriteMetadata(n.tags, replacements);
      final metadataChanged = nextTags != n.tags;
      if (metadataChanged) {
        n.tags = nextTags;
        if (!convertedInline) {
          // A tag which existed only in the tag bar becomes a plain word.
          // Append rather than replacing any existing marked whitespace.
          final plainWord = norm.substring(1);
          final block = n.blocks.where((b) => b['type'] == 'text').lastOrNull;
          if (block != null) {
            final current = (block['text'] as String?) ?? '';
            final separator =
                current.isEmpty ||
                    current.substring(current.length - 1).trim().isEmpty
                ? ''
                : ' ';
            block['text'] = '$current$separator$plainWord';
          } else {
            n.blocks.add({
              'id': uid(),
              'type': 'text',
              'text': plainWord,
              'marks': <dynamic>[],
            });
          }
        }
      }
      if (convertedInline || metadataChanged) {
        touched++;
        changed(n);
      }
    }
    await flush();
    notifyListeners();
    return touched;
  }

  void trash(Note n) {
    if (Platform.isAndroid) unawaited(Native.hideWidgetNote(n.id));
    n.deleted = DateTime.now().millisecondsSinceEpoch;
    changed(n);
  }

  void restore(Note n) {
    n.deleted = null;
    changed(n);
  }

  Future<void> purge(Note n) async {
    _noteSearchIndex.clear();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    if (Platform.isAndroid) {
      _widgetInvalidating.add(n.id);
      await Native.hideWidgetNote(n.id);
    }
    await _enqueue(() async {
      await _attachmentTransaction((_) async {
        await db.put(n.id, 'note', {
          ...n.json(),
          'purged': true,
          'title': '',
          'tags': '',
          'blocks': [],
          'cipher': '',
          'locked': false,
          'updated': stamp,
        });
        await _removeStoredAttachmentsForNote(n.id);
        await db.execute(
          'DELETE FROM recent_notes WHERE note_id=${NoteDatabase.quote(n.id)}',
        );
      });
      n.purged = true;
      _widgetInvalidating.remove(n.id);
      n.title = '';
      n.tags = '';
      n.blocks = [];
      n.cipher = '';
      n.locked = false;
      unlocked.remove(n.id);
      n.updated = stamp;
      await _finishAttachmentCleanup();
      await Native.notifyChanged(noteId: n.id);
      await db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      _scheduleEditSync();
    });
  }

  Future<bool> verifyIdentity() async =>
      await Native.call('authenticate') == true;

  Future<void> protect(Note n) async {
    _noteSearchIndex.clear();
    if (n.locked) return;
    if (!await verifyIdentity()) {
      throw StateError(
        t(
          'Device authentication was cancelled or is unavailable.',
          'Проверка устройства отменена или недоступна.',
        ),
      );
    }
    if (Platform.isAndroid) {
      _widgetInvalidating.add(n.id);
      await Native.hideWidgetNote(n.id);
    }
    await _enqueue(() async {
      if (n.locked || n.purged) {
        _widgetInvalidating.remove(n.id);
        return;
      }
      await _hydrateAttachments(n, requireBytes: true);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final cipher = await Native.protect(jsonEncode(n.content()));
      await _attachmentTransaction((_) async {
        await db.put(n.id, 'note', {
          ...n.json(),
          'locked': true,
          'cipher': cipher,
          'blocks': [],
          'title': '',
          'tags': '',
          'updated': stamp,
        });
        await _removeStoredAttachmentsForNote(n.id);
      });
      n.cipher = cipher;
      n.locked = true;
      n.updated = stamp;
      unlocked.add(n.id);
      await _finishAttachmentCleanup();
      await db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      await db.execute('VACUUM');
      await Native.notifyChanged(noteId: n.id);
      _widgetInvalidating.remove(n.id);
    });
  }

  Future<void> unlock(Note n) async {
    n.loadContent(await Native.unprotect(n.cipher));
    unlocked.add(n.id);
    notifyListeners();
  }

  Future<void> unprotect(Note n) async {
    if (!unlocked.contains(n.id)) await unlock(n);
    n.locked = false;
    n.cipher = '';
    _widgetInvalidating.remove(n.id);
    changed(n);
  }

  Future<void> lockAll() async {
    _noteSearchIndex.clear();
    await flush();
    for (final n in notes.where((n) => n.locked)) {
      n.title = '';
      n.tags = '';
      n.blocks = [];
    }
    unlocked.clear();
    notifyListeners();
  }

  SortConfig effectiveSort(String viewId) {
    final folder = folders
        .where((f) => f.id == viewId && !f.removed)
        .firstOrNull;
    if (folder != null && (folder.sortBy != null || folder.sortAsc != null)) {
      final by = folder.sortBy ?? sort;
      final asc = folder.sortAsc ?? (by == 'title' ? true : sortAsc);
      return SortConfig(by: by, asc: asc, isCustom: true);
    }
    final custom = viewSorts[viewId];
    if (custom != null) {
      return SortConfig(by: custom.by, asc: custom.asc, isCustom: true);
    }
    final defaultAsc = sort == 'title' ? !sortAsc : sortAsc;
    return SortConfig(by: sort, asc: defaultAsc, isCustom: false);
  }

  Future<void> setSortForView(
    String viewId, {
    String? by,
    bool? asc,
    bool resetToDefault = false,
  }) async {
    final folder = folders
        .where((f) => f.id == viewId && !f.removed)
        .firstOrNull;
    if (folder != null) {
      if (resetToDefault) {
        folder.sortBy = null;
        folder.sortAsc = null;
      } else {
        final current = effectiveSort(viewId);
        final nextBy = by ?? current.by;
        final nextAsc =
            asc ??
            (by != null && by != current.by
                ? (nextBy == 'title')
                : current.asc);
        folder.sortBy = nextBy;
        folder.sortAsc = nextAsc;
      }
      await folderSave(folder);
      return;
    }

    if (resetToDefault) {
      viewSorts.remove(viewId);
    } else {
      final current = effectiveSort(viewId);
      final nextBy = by ?? current.by;
      final nextAsc =
          asc ??
          (by != null && by != current.by ? (nextBy == 'title') : current.asc);
      viewSorts[viewId] = (by: nextBy, asc: nextAsc);
    }
    final encoded = jsonEncode({
      for (final e in viewSorts.entries)
        e.key: {'by': e.value.by, 'asc': e.value.asc},
    });
    await db.setting('viewSorts', encoded);
    await Native.notifyChanged();
    notifyListeners();
  }

  /// Returns active grouping mode for [viewId]: `'date'`, `'tags'`, or `'none'`.
  String effectiveGroup(String viewId) {
    final folder = folders
        .where((f) => f.id == viewId && !f.removed)
        .firstOrNull;
    if (folder != null &&
        folder.groupBy != null &&
        validGroupingModes.contains(folder.groupBy)) {
      return folder.groupBy!;
    }
    final custom = viewGroups[viewId];
    if (custom != null && validGroupingModes.contains(custom)) {
      return custom;
    }
    return defaultGroupBy;
  }

  Future<void> setGroupForView(String viewId, String groupBy) async {
    final normalized = validGroupingModes.contains(groupBy)
        ? groupBy
        : 'date';
    final folder = folders
        .where((f) => f.id == viewId && !f.removed)
        .firstOrNull;
    if (folder != null) {
      folder.groupBy = normalized;
      await folderSave(folder);
      return;
    }
    viewGroups[viewId] = normalized;
    await db.setting('viewGroups', jsonEncode(viewGroups));
    await Native.notifyChanged();
    notifyListeners();
  }

  NoteGrouping groupingForDialog(String viewId) {
    final cfg = effectiveSort(viewId);
    final mode = effectiveGroup(viewId);
    return (criterion: legacyGrouping(mode,cfg.by),
      ascending: mode == 'tags' ? true : cfg.asc);
  }

  /// Persist both fields together, preserving older readers' known sort keys.
  Future<void> setGroupingForView(String viewId, NoteGrouping grouping) async {
    final criterion = grouping.criterion;
    final by = switch (criterion) {
      NoteGroupingCriterion.created => 'created',
      NoteGroupingCriterion.updated => 'updated',
      _ => 'title',
    };
    final folder = folders.where((f)=>f.id==viewId && !f.removed).firstOrNull;
    if (folder != null) {
      folder.groupBy=criterion.name;
      folder.sortBy=by;
      folder.sortAsc=grouping.ascending;
      await folderSave(folder);
      return;
    }
    final nextGroups={...viewGroups,viewId:criterion.name};
    final nextSorts={...viewSorts,viewId:(by:by,asc:grouping.ascending)};
    final sortJson=jsonEncode({for(final e in nextSorts.entries)
      e.key:{'by':e.value.by,'asc':e.value.asc}});
    await db.execute("INSERT OR REPLACE INTO settings VALUES ('viewGroups',${NoteDatabase.quote(jsonEncode(nextGroups))}),('viewSorts',${NoteDatabase.quote(sortJson)})");
    viewGroups[viewId]=criterion.name;
    viewSorts[viewId]=(by:by,asc:grouping.ascending);
    await Native.notifyChanged();
    notifyListeners();
  }

  /// Display order shared by the notes column and keyboard navigation. New
  /// criteria use true group-first sorting, not repeated adjacent labels.
  List<Note> listVisible(String view,String query,{Set<String>? selectedTags}) {
    final notes=visible(view,query,selectedTags:selectedTags);
    final mode=effectiveGroup(view);
    final criterion=explicitGrouping(mode);
    if(criterion!=null) {
      return orderGroupedNotes(notes,folders,(criterion:criterion,
        ascending:effectiveSort(view).asc));
    }
    if(mode=='tags' && view!=SystemFolders.recent) {
      notes.sort((a,b) {
        if(a.pinned!=b.pinned) return a.pinned?-1:1;
        final ga=primaryNoteTag(a),gb=primaryNoteTag(b);
        if(ga==gb)return 0;
        if(ga.isEmpty)return 1;
        if(gb.isEmpty)return -1;
        return ga.compareTo(gb);
      });
    }
    return notes;
  }

  void _loadAccent(String? saved, String? custom) {
    final activeHex = AccentHex.normalize(saved);
    customAccentHex = activeHex ?? AccentHex.normalize(custom);
    accent = activeHex ?? (AccentHex.presetIds.contains(saved) ? saved! : 'amber');
  }

  /// Apply a confirmed swatch atomically. Preset selection never erases it.
  /// Stored in device preferences only, with no change to note/sync records.
  Future<void> setCustomAccent(String raw) async {
    final hex = AccentHex.normalize(raw);
    if (hex == null) throw ArgumentError.value(raw, 'raw', 'Expected #RRGGBB');
    final quoted = NoteDatabase.quote(hex);
    await db.execute("INSERT OR REPLACE INTO settings VALUES ('accent',$quoted),('customAccentHex',$quoted)");
    accent = customAccentHex = hex;
    await Native.notifyChanged();
    notifyListeners();
  }

  Future<void> preference(String key, String value) async {
    if (key == 'showSystemFolders') {
      // Device-only layout preference: never change the selected view or
      // any note/folder records. Legacy/unknown values stay expanded.
      final expanded = value != 'false';
      await db.setting(key, expanded.toString());
      showSystemFolders = expanded;
      notifyListeners();
      return;
    }
    if (key == 'accent' && AccentHex.normalize(value) != null) {
      await setCustomAccent(value);
      return;
    }
    // Also repair older/partial local profiles where the active custom HEX
    // existed but its remembered setting did not. A preset must not erase it.
    if (key == 'accent' && AccentHex.presetIds.contains(value) && customAccentHex != null) {
      await db.execute("INSERT OR REPLACE INTO settings VALUES ('accent',${NoteDatabase.quote(value)}),('customAccentHex',${NoteDatabase.quote(customAccentHex!)})");
      accent = value;
      await Native.notifyChanged();
      notifyListeners();
      return;
    }
    switch (key) {
      case 'language':
        language = value;
      case 'theme':
        theme = value;
      case 'accent':
        accent = value;
      case 'sort':
        sort = value;
      case 'sortAsc':
        sortAsc = value == 'true';
      case 'sidebarWidth':
        sidebarWidth = (double.tryParse(value) ?? defaultSidebarWidth).clamp(
          180.0,
          380.0,
        );
      case 'listWidth':
        listWidth = (double.tryParse(value) ?? defaultListWidth).clamp(
          240.0,
          520.0,
        );
      case 'outlineWidth':
        outlineWidth = (double.tryParse(value) ?? defaultOutlineWidth).clamp(
          168.0,
          360.0,
        );
      case 'showOutline':
        showOutline = value == 'true';
      case 'showFolders':
        showFolders = value != 'false';
      case 'showGlobalTags':
        showGlobalTags = value != 'false';
      case 'typographicReplacements':
        typographicReplacements = value != 'false';
      case 'autoCorrect':
        autoCorrect = value != 'false';
      case 'autoSortChecklists':
        autoSortChecklists = value == 'true';
      case 'defaultGroupBy':
        defaultGroupBy = const ['date', 'tags', 'none'].contains(value)
            ? value
            : 'date';
      case 'compactNoteList':
        compactNoteList = value == 'true';
      case 'openLastNoteOnStartup':
        openLastNoteOnStartup = value == 'true';
      case 'tagMatchMode':
        tagMatchMode = value == 'any' ? 'any' : 'all';
      case 'quickNoteAlwaysOnTop':
        quickNoteAlwaysOnTop = value != 'false';
      case 'quickNoteResumeLast':
        quickNoteResumeLast = value != 'false';
      case 'quickNoteHotCorner':
        quickNoteHotCorner = value;
      case 'quickNoteHotkey':
        quickNoteHotkey = value;
    }
    await db.setting(key, value);
    if (const [
      'language',
      'theme',
      'accent',
      'sort',
      'sortAsc',
    ].contains(key)) {
      await Native.notifyChanged();
    }
    notifyListeners();
  }

  Future<void> resetLayout() async {
    sidebarWidth = defaultSidebarWidth;
    listWidth = defaultListWidth;
    outlineWidth = defaultOutlineWidth;
    showOutline = false;
    showFolders = true;
    await db.setting('sidebarWidth', '$defaultSidebarWidth');
    await db.setting('listWidth', '$defaultListWidth');
    await db.setting('outlineWidth', '$defaultOutlineWidth');
    await db.setting('showOutline', 'false');
    await db.setting('showFolders', 'true');
    notifyListeners();
  }

  /// Builds a map from every active regular folder ID to the set containing
  /// itself and all nested descendant folder IDs, so Smart Folder `folder`
  /// rules automatically include existing notes inside subfolders.
  Map<String, Set<String>> folderDescendantMap() {
    final active = folders.where((f) => !f.removed && f.rule == null).toList();
    final map = <String, Set<String>>{};
    for (final root in active) {
      final family = <String>{root.id};
      bool added = true;
      while (added) {
        added = false;
        for (final f in active) {
          if (family.contains(f.parent) && family.add(f.id)) {
            added = true;
          }
        }
      }
      map[root.id] = family;
    }
    return map;
  }

  /// Evaluates [rule] against [n] with full folder hierarchy awareness.
  bool matchesSmartRule(
    Note n,
    SmartFolderRule rule, {
    Map<String, Set<String>>? folderDescendants,
  }) => rule.matches(
    n,
    folderDescendants: folderDescendants ?? folderDescendantMap(),
  );

  final NoteSearchIndex _noteSearchIndex;

  List<Note> visible(
    String view,
    String query, {
    Set<String>? selectedTags,
    String? tagMatch,
  }) {
    final result = _matchingNotes(
      view,
      query,
      selectedTags: selectedTags,
      tagMatch: tagMatch,
    ).toList();

    if (view == SystemFolders.recent && !viewSorts.containsKey(view)) {
      result.sort((a, b) => (b.openedAt ?? 0).compareTo(a.openedAt ?? 0));
      return result;
    }

    final cfg = effectiveSort(view);
    result.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final cmp = switch (cfg.by) {
        'title' => a.effectiveTitle.toLowerCase().compareTo(
          b.effectiveTitle.toLowerCase(),
        ),
        'created' => a.created.compareTo(b.created),
        _ => a.updated.compareTo(b.updated),
      };
      return cfg.asc ? cmp : -cmp;
    });
    return result;
  }

  int countForView(String view) => _matchingNotes(view, '').length;

  Iterable<Note> _matchingNotes(
    String view,
    String query, {
    Set<String>? selectedTags,
    String? tagMatch,
  }) {
    Folder? folder;
    for (final f in folders) {
      if (f.id == view) folder = f;
    }
    final descendants = folder?.rule != null ? folderDescendantMap() : null;
    final parsedFolderRule =
        folder?.rule != null ? SmartFolderRule.parse(folder!.rule!) : null;
    final activeTags = selectedTags == null
        ? const <String>{}
        : selectedTags
              .map(TagUtils.normalize)
              .where((t) => t.isNotEmpty)
              .toSet();
    final matchAllTags = (tagMatch ?? tagMatchMode) != 'any';
    final q = SearchQuery(query);
    final words = q.words;
    final canSkip = words.isEmpty ? null : _noteSearchIndex.lookup(
      notes, words, notifyListeners,
    );
    return notes.where((n) {
      if (n.purged) return false;
      if (view == SystemFolders.deleted) return n.deleted != null;
      if (n.deleted != null) return false;
      bool inView;
      if (activeTags.isNotEmpty) {
        if (n.locked) {
          inView = false;
        } else {
          final nt = n.tagSet;
          inView = matchAllTags
              ? activeTags.every(nt.contains)
              : activeTags.any(nt.contains);
        }
      } else {
        inView = switch (view) {
          SystemFolders.all => true,
          SystemFolders.pinned => n.pinned,
          SystemFolders.recent => n.openedAt != null,
          SystemFolders.quickNotes =>
            n.folder == SystemFolders.quickNotes || n.source == 'quick',
          SystemFolders.imported =>
            n.folder == SystemFolders.imported || n.source == 'imported',
          SystemFolders.callRecordings =>
            n.folder == SystemFolders.callRecordings ||
                n.source == 'call_recording',
          SystemFolders.checklist => !n.locked && n.matchesRule('checklist'),
          SystemFolders.attachments =>
            !n.locked && n.matchesRule('attachments'),
          _ =>
            view.startsWith('#')
                ? (!n.locked && n.tagSet.contains(view.toLowerCase()))
                : (parsedFolderRule != null
                      ? matchesSmartRule(
                          n,
                          parsedFolderRule,
                          folderDescendants: descendants,
                        )
                      : n.folder == view),
        };
      }
      return inView &&
          (q.isEmpty ||
              (!n.locked && !(canSkip?.call(n) ?? false) &&
                  q.matches(n.plain)));
    });
  }

  Map<String, dynamic> bundle({bool includeProtected = false}) => {
    'format': 'folio',
    'version': 1,
    'notes': notes
        .where((n) => includeProtected || !n.locked)
        .map((n) => n.json())
        .toList(),
    'folders': folders.map((f) => f.json()).toList(),
  };

  Future<void> merge(
    Map<String, dynamic> data, {
    Map<String, Map<String, dynamic>>? webDavExpected,
  }) async {
    _noteSearchIndex.clear();
    if (data['format'] != 'folio' ||
        data['version'] != 1 ||
        data['notes'] is! List ||
        data['folders'] is! List) {
      throw const FormatException('This is not a supported notes backup.');
    }
    // Validate the entire input before changing the library.
    final incoming = (data['notes'] as List)
        .map((j) => Note.from(Map<String, dynamic>.from(j)))
        .toList();
    final incomingFolders = (data['folders'] as List)
        .map((j) => Folder.from(Map<String, dynamic>.from(j)))
        .toList();
    for (final n in incoming) {
      for (final b in n.blocks.where((b) => b['type'] == 'file')) {
        // Backups transport bytes. Never resolve a sender's local file names.
        if (b['data'] is! String) {
          throw const FormatException('Backup is missing attachment bytes.');
        }
        b.remove('attachmentId');
        b.remove('relPath');
      }
    }
    bool acceptNote(Note? old, Note n) {
      if (webDavExpected == null) return old == null || old.updated < n.updated;
      if (old?.locked == true || n.locked) return false;
      return dav.sameDav(
        old == null ? null : dav.portableNote(old.json()),
        webDavExpected['n:${n.id}'],
      );
    }
    bool acceptFolder(Folder? old, Folder f) {
      if (webDavExpected == null) return old == null || old.updated < f.updated;
      return dav.sameDav(old?.json(), webDavExpected['f:${f.id}']);
    }

    _applyingRemoteMerge = true;
    try {
      await _enqueue(() async {
        await _attachmentTransaction((created) async {
          for (final n in incoming) {
            final old = notes.where((x) => x.id == n.id).firstOrNull;
            if (acceptNote(old, n)) {
              if (Platform.isAndroid && (n.locked || n.purged || n.deleted != null)) {
                await Native.hideWidgetNote(n.id);
              }
              final prepared = await _prepareRecordForStorage(
                n,
                n.json(),
                created,
              );
              await db.put(n.id, 'note', prepared);
              // Incoming notes are private until the transaction commits.
              _applyCommittedFiles(n, prepared);
              if (n.locked || n.purged) await _removeStoredAttachmentsForNote(n.id);
            }
          }
          for (final f in incomingFolders) {
            final old = folders.where((x) => x.id == f.id).firstOrNull;
            if (acceptFolder(old, f)) {
              await db.put(f.id, 'folder', f.json());
            }
          }
        });
        for (final n in incoming) {
          final index = notes.indexWhere((x) => x.id == n.id);
          if (!acceptNote(index < 0 ? null : notes[index], n)) continue;
          if (index < 0) {
            notes.add(n);
          } else {
            notes[index] = n;
            unlocked.remove(n.id);
          }
        }
        for (final f in incomingFolders) {
          final index = folders.indexWhere((x) => x.id == f.id);
          if (!acceptFolder(index < 0 ? null : folders[index], f)) continue;
          if (index < 0) {
            folders.add(f);
          } else {
            folders[index] = f;
          }
        }
        notifyListeners();
        await _finishAttachmentCleanup();
        if (Platform.isAndroid) {
          for (final n in incoming) {
            await Native.notifyChanged(noteId: n.id, widgetAllow: widgetNote(n.id) != null);
          }
        }
      });
    } finally {
      _applyingRemoteMerge = false;
    }
  }

  /// Adds missing notes and optionally restores selected revisions as separate
  /// copies. Unlike WebDAV merging, an archive never updates existing rows.
  Future<({int newNotes, int restoredCopies})> importBackup(
    NotesBackup archive, {
    Set<String> restoreCopies = const {},
  }) async {
    final requestedCopies = Set<String>.of(restoreCopies);
    var imported = <Note>[];
    var addedFolders = <Folder>[];
    var restored = 0;
    await _enqueue(() async {
      await _attachmentTransaction((created) async {
        final savedIds = (await db.query('SELECT id FROM records')).toSet();
        final protected = {
          for (final n in notes)
            if (n.locked) n.id,
        };
        // A separate editor window can have committed a lock while this
        // window still reflects the preview. Check selected persisted sources.
        for (final id in requestedCopies.where(savedIds.contains)) {
          final rows = await db.query(
            "SELECT payload FROM records WHERE kind='note' AND "
            "id=${NoteDatabase.quote(id)}",
          );
          if (rows.isEmpty) {
            protected.add(id);
          } else {
            final row = jsonDecode(rows.single) as Map<String, dynamic>;
            if (row['locked'] == true) {
              protected.add(id);
            }
          }
        }
        final plan = archive.plan(
          occupiedIds: {
            ...savedIds,
            ...notes.map((n) => n.id),
            ...folders.map((f) => f.id),
          },
          protectedIds: protected,
          requestedCopies: requestedCopies,
          removedFolders: {
            for (final f in folders)
              if (f.removed) f.id,
          },
        );

        Future<void> insertRecord(
          String id, String kind, Map<String, dynamic> record,
        ) => db.execute(
          'INSERT INTO records VALUES ('
          '${NoteDatabase.quote(id)},${NoteDatabase.quote(kind)},'
          '${NoteDatabase.quote(jsonEncode(record))})',
        );

        for (final n in plan.notes) {
          final prepared = await _prepareRecordForStorage(n, n.json(), created);
          await insertRecord(n.id, 'note', prepared);
          _applyCommittedFiles(n, prepared);
        }
        for (final f in plan.folders) {
          await insertRecord(f.id, 'folder', f.json());
        }
        imported = plan.notes;
        addedFolders = plan.folders;
        restored = plan.copyIds.length;
      });
      notes.addAll(imported);
      folders.addAll(addedFolders);
      _noteSearchIndex.clear();
      notifyListeners();
      if (imported.isNotEmpty || addedFolders.isNotEmpty) _scheduleEditSync();
    });
    return (
      newNotes: imported.where((n) => !n.purged).length - restored,
      restoredCopies: restored,
    );
  }

  Future<void> backup() async {
    await flush();
    for (final n in notes) {
      await _hydrateAttachments(n, requireBytes: true);
    }
    await Native.export(
      'notes-backup.folio',
      base64Encode(utf8.encode(jsonEncode(bundle(includeProtected: true)))),
    );
  }

  /// Normalizes a WebDAV URL into a concrete HTTPS file URL.
  ///
  /// - Nextcloud base URL ending at `/remote.php/dav/files/<user>[/]` ->
  ///   automatically appends `/MANGOnotes/sync.folio`.
  /// - Nextcloud URL ending at `/remote.php/dav/files[/]` with [user] ->
  ///   automatically inserts `<user>/MANGOnotes/sync.folio`.
  /// - Any folder URL (e.g. `.../MyFolder/` or `.../MyFolder`) ->
  ///   appends `/sync.folio`.
  /// - Concrete file URLs ending in `.folio` or `.json` are kept intact.
  static String normalizeWebDavEndpoint(String raw, [String user = '']) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority) return trimmed;
    final cleanUser = user.trim();
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final hasTrailingSlash = uri.path.endsWith('/');

    if (!hasTrailingSlash && segs.isNotEmpty) {
      final last = segs.last.toLowerCase();
      if (last.endsWith('.folio') || last.endsWith('.json')) {
        return uri.toString();
      }
    }

    final lowerSegs = segs.map((s) => s.toLowerCase()).toList();
    final filesIdx = lowerSegs.indexOf('files');
    if (filesIdx >= 1 && lowerSegs[filesIdx - 1] == 'dav') {
      if (segs.length == filesIdx + 1) {
        final nextSegs = [
          ...segs,
          if (cleanUser.isNotEmpty) cleanUser,
          'MANGOnotes',
          'sync.folio',
        ];
        return uri.replace(pathSegments: nextSegs).toString();
      }
      if (segs.length == filesIdx + 2) {
        return uri
            .replace(pathSegments: [...segs, 'MANGOnotes', 'sync.folio'])
            .toString();
      }
      if (!hasTrailingSlash && segs.last.contains('.')) {
        return uri.toString();
      }
      return uri.replace(pathSegments: [...segs, 'sync.folio']).toString();
    }

    if (segs.isEmpty) {
      return uri
          .replace(pathSegments: const ['MANGOnotes', 'sync.folio'])
          .toString();
    }
    if (!hasTrailingSlash && segs.last.contains('.')) {
      return uri.toString();
    }
    return uri.replace(pathSegments: [...segs, 'sync.folio']).toString();
  }

  static bool isIncrementalWebDavEndpoint(String endpoint) =>
      Uri.tryParse(endpoint)?.pathSegments.lastOrNull ==
      dav.IncrementalWebDav.filename;

  /// A normal Nextcloud folder resolves to the compatibility filename. Build
  /// a separate V2 draft only for that canonical name; custom legacy files need
  /// an explicit export/import, not a misleading automatic migration.
  static String? incrementalWebDavEndpoint(String endpoint) {
    final uri = Uri.tryParse(endpoint);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.pathSegments.lastOrNull != 'sync.folio') {
      return null;
    }
    return uri.replace(pathSegments: [
      ...uri.pathSegments.take(uri.pathSegments.length - 1),
      dav.IncrementalWebDav.filename,
    ]).toString();
  }

  bool matchesSavedDavProfile(String endpoint, String user, String password) =>
      hasWebDavConfig && user == webDavUser && password == webDavPassword &&
      normalizeWebDavEndpoint(endpoint, user) ==
          normalizeWebDavEndpoint(webDavUrl, webDavUser);

  /// Explicitly try a draft before enabling background sync on that address.
  /// A failed attempt leaves the previously saved connection active.
  Future<void> connectWebDav({
    required String endpoint,
    required String user,
    required String password,
    required bool syncOnStartup,
    required bool syncOnEdit,
  }) async {
    if(mangoDriveQaMode)throw StateError('WebDAV is disabled in the isolated test build.');
    if (syncing || changingSyncProvider) {
      throw StateError(t('Sync is already running.', 'Обмен уже идёт.'));
    }
    _connectingWebDav = true;
    final switching =
        syncProvider!='webdav' || endpoint != webDavUrl || user != webDavUser || password != webDavPassword;
    final previousError = lastSyncError;
    final previousSynced = lastSyncedAt;
    final previousSyncedRevision = _syncedWebDavRevision;
    final previousAuthPaused = _webDavAuthPaused;
    final previousRetryAt = _webDavRetryAt;
    if (switching) {
      _webDavAuthPaused = false;
      _webDavRetryAt = null;
    }
    try {
      await sync(endpoint, user, password);
      await saveWebDavConfig(
        url: endpoint,
        user: user,
        password: password,
        syncOnStartup: syncOnStartup,
        syncOnEdit: syncOnEdit,
      );
    } catch (_) {
      if (switching) {
        lastSyncError = previousError;
        lastSyncedAt = previousSynced;
        _syncedWebDavRevision = previousSyncedRevision;
        _webDavAuthPaused = previousAuthPaused;
        _webDavRetryAt = previousRetryAt;
        notifyListeners();
      }
      rethrow;
    } finally {
      _connectingWebDav = false;
      _resumePendingWebDavSync();
    }
  }

  /// Persists WebDAV sync settings securely (encrypting App Password via
  /// Windows DPAPI / AndroidKeyStore).
  Future<void> saveWebDavConfig({
    String? url,
    String? user,
    String? password,
    bool? syncOnStartup,
    bool? syncOnEdit,
  }) async {
    final activate = _connectingWebDav;
    final nextUrl = url?.trim();
    final nextUser = user?.trim();
    final changedCredentials =
        (nextUrl != null && nextUrl != webDavUrl) ||
        (nextUser != null && nextUser != webDavUser) ||
        (password != null && password != webDavPassword);
    final settings = <String, String>{
      if (nextUrl != null) 'webDavUrl': nextUrl,
      if (nextUser != null) 'webDavUser': nextUser,
      if (syncOnStartup != null)
        'webDavSyncOnStartup': syncOnStartup.toString(),
      if (syncOnEdit != null) 'webDavSyncOnEdit': syncOnEdit.toString(),
      if (activate) 'syncProvider':'webdav',
      if (activate && syncProviderChoicePending) 'syncProviderChoicePending':'false',
    };
    if (password != null && (password.isEmpty || changedCredentials)) {
      final cipher = password.isEmpty ? '' : await Native.protectSecret(password);
      if (password.isNotEmpty && cipher.isEmpty) {
        throw StateError(t(
          'Could not store the app password securely.',
          'Не удалось сохранить пароль приложения безопасно.',
        ));
      }
      settings['webDavPassCipher'] = cipher;
    }
    await _writeWebDavSettings(settings);
    if (activate) {
      syncProvider = 'webdav';
      _syncProviderChoicePending = false;
    }
    if (changedCredentials) {
      _webDavAuthPaused = false;
      _webDavRetryAt = null;
    }
    if (nextUrl != null) webDavUrl = nextUrl;
    if (nextUser != null) webDavUser = nextUser;
    if (password != null) webDavPassword = password;
    if (syncOnStartup != null) webDavSyncOnStartup = syncOnStartup;
    if (syncOnEdit != null) {
      webDavSyncOnEdit = syncOnEdit;
      if (!syncOnEdit && syncProvider=='webdav') {
        _editSyncTimer?.cancel();
        _editSyncTimer = null;
        _pendingEditSync = false;
      }
    }
    notifyListeners();
  }

  /// Persist endpoint, preferences and the sealed password in one database
  /// statement. A failed write cannot leave a mixed profile on restart.
  Future<void> _writeWebDavSettings(Map<String, String> settings) {
    if (settings.isEmpty) return Future<void>.value();
    final values = settings.entries
        .map((e) => '(${NoteDatabase.quote(e.key)},${NoteDatabase.quote(e.value)})')
        .join(',');
    return _enqueue(
      () => db.execute('INSERT OR REPLACE INTO settings VALUES $values'),
      affectSaveState: false,
    );
  }

  Future<void> clearWebDavConfig() async {
    if(syncing || changingSyncProvider)throw StateError('Sync is already running.');
    await _writeWebDavSettings({
      'webDavUrl': '',
      'webDavUser': '',
      'webDavPassCipher': '',
      'webDavSyncOnEdit': 'false',
      if(syncProvider=='webdav') 'syncProvider':'none',
    });
    _webDavAuthPaused = false;
    _webDavRetryAt = null;
    if(syncProvider=='webdav') {
      syncProvider='none';
      stopSync();
      _pendingEditSync=false;
      lastSyncError='';
      lastSyncedAt=null;
    }
    webDavUrl = '';
    webDavUser = '';
    webDavPassword = '';
    webDavSyncOnEdit = false;
    notifyListeners();
  }

  Future<void> _ensureRemoteParentFolder(
    HttpClient client,
    Uri fileUri,
    String auth,
  ) async {
    final segs = fileUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length <= 1) return;
    final parentUri = fileUri.replace(
      pathSegments: segs.sublist(0, segs.length - 1),
    );
    final mk = await client
        .openUrl('MKCOL', parentUri)
        .timeout(const Duration(seconds: 15));
    mk.headers.set('Authorization', auth);
    final res = await mk.close().timeout(const Duration(seconds: 15));
    await res.drain();
    if (res.statusCode >= 400 && res.statusCode != 405) {
      throw _webDavStatus(res, 'create folder');
    }
  }

  /// Tests WebDAV HTTPS endpoint connectivity, credentials, file existence,
  /// and ETag support without modifying any local or remote data.
  Future<WebDavCheckResult> testWebDavConnection(
    String endpoint,
    String user,
    String password,
  ) async {
    final normalized = normalizeWebDavEndpoint(endpoint, user);
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) {
      return WebDavCheckResult(
        ok: false,
        statusCode: 0,
        latencyMs: 0,
        fileExists: false,
        supportsEtag: false,
        message: t(
          'Enter a valid HTTPS WebDAV URL.',
          'Введите корректный HTTPS-адрес WebDAV.',
        ),
      );
    }
    final sw = Stopwatch()..start();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final auth = 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
      final req = await client.headUrl(uri).timeout(const Duration(seconds: 12));
      req.followRedirects = false;
      req.headers.set('Authorization', auth);
      var res = await req.close().timeout(const Duration(seconds: 12));
      await res.drain();
      if (res.statusCode == 405 || res.statusCode == 501) {
        final get = await client.getUrl(uri).timeout(const Duration(seconds: 12));
        get.followRedirects = false;
        get.headers.set('Authorization', auth);
        res = await get.close().timeout(const Duration(seconds: 12));
        await res.drain();
      }
      sw.stop();
      final code = res.statusCode;
      final etag = res.headers.value('etag');
      final strong = dav.isStrongDavEtag(etag);
      if (code >= 200 && code < 300) {
        return WebDavCheckResult(
          ok: true,
          statusCode: code,
          latencyMs: sw.elapsedMilliseconds,
          fileExists: true,
          supportsEtag: strong,
          message: t(
            'Connected (${sw.elapsedMilliseconds} ms) · Remote backup found${strong ? '' : ' (no strong ETag)'}.',
            'Подключение успешно (${sw.elapsedMilliseconds} мс) · Файл найден${strong ? '' : ' (без сильного ETag)'}.',
          ),
        );
      }
      if (code == 404 || code == 409) {
        return WebDavCheckResult(
          ok: true,
          statusCode: code,
          latencyMs: sw.elapsedMilliseconds,
          fileExists: false,
          supportsEtag: false,
          message: t(
            'Address reached (${sw.elapsedMilliseconds} ms) · No readable sync file yet. This does not verify write permission.',
            'Адрес отвечает (${sw.elapsedMilliseconds} мс) · Читаемого файла пока нет. Право записи не проверено.',
          ),
        );
      }
      if (code == 401 || code == 403) {
        return WebDavCheckResult(
          ok: false,
          statusCode: code,
          latencyMs: sw.elapsedMilliseconds,
          fileExists: false,
          supportsEtag: false,
          message: t(
            'Authentication failed (HTTP $code). Check username and app password.',
            'Ошибка авторизации (HTTP $code). Проверьте логин и пароль приложения.',
          ),
        );
      }
      return WebDavCheckResult(
        ok: false,
        statusCode: code,
        latencyMs: sw.elapsedMilliseconds,
        fileExists: false,
        supportsEtag: false,
        message: t(
          'Server responded with HTTP $code.',
          'Сервер вернул код HTTP $code.',
        ),
      );
    } catch (e) {
      sw.stop();
      return WebDavCheckResult(
        ok: false,
        statusCode: 0,
        latencyMs: sw.elapsedMilliseconds,
        fileExists: false,
        supportsEtag: false,
        message: t('Connection failed: $e', 'Не удалось подключиться: $e'),
      );
    } finally {
      client.close(force: true);
    }
  }

  int _localWebDavRevision = 0;
  int _syncedWebDavRevision = 0;
  bool get hasUnsyncedWebDavChanges =>
      hasWebDavConfig && _localWebDavRevision != _syncedWebDavRevision;

  int get webDavConflictCount => notes.where((note) =>
      note.id.startsWith('conflict-') &&
      !note.purged && !note.locked && note.deleted == null).length;

  // In-memory gate for the final update handoff; no preferences are changed.
  bool _updateHandoff = false;
  bool get updateHandoffActive => _updateHandoff;
  bool beginUpdateHandoff() {
    if (_updateHandoff || syncing || changingSyncProvider || syncPending ||
        hasUnsyncedSyncChanges || saveFailed) return false;
    _updateHandoff = true;
    return true;
  }
  void endUpdateHandoff() {
    if (!_updateHandoff) return;
    _updateHandoff = false;
    _resumePendingWebDavSync();
  }

  bool syncing = false;
  bool _connectingWebDav = false;
  bool _webDavAuthPaused = false;
  DateTime? _webDavRetryAt;

  bool get _webDavCoolingDown =>
      _webDavRetryAt?.isAfter(DateTime.now()) ?? false;

  dav.DavException _webDavStatus(HttpClientResponse r, String operation) =>
      dav.davFailure(r.statusCode, operation, r.headers.value('Retry-After'));

  Future<void> _syncV2(Uri uri, String user, dav.DavTransport transport) async {
    final local = <String, Map<String, dynamic>>{};
    final protected = <String>{};
    final readSources = <String, (String?, String?)>{};
    for (final n in notes) {
      if (n.locked) {
        protected.add('n:${n.id}');
        continue;
      }
      final portable = dav.portableNote(n.json());
      local['n:${n.id}'] = portable;
      if (!n.purged) {
        final blocks = portable['blocks'] as List;
        for (var i = 0; i < blocks.length; i++) {
          final b = blocks[i] as Map;
          if (b['type'] == 'file') {
            final original = n.blocks[i];
            readSources[b['sha256'] as String] = (
              original['relPath'] as String?,
              original['data'] as String?,
            );
          }
        }
      }
    }
    for (final f in folders) {
      local['f:${f.id}'] = f.json();
    }
    final key = 'webDavV2:${dav.davDigest(utf8.encode(jsonEncode([uri.toString(), user])))}';
    final last = await db.getSetting(key);
    final previous = last == null
        ? <String, String>{}
        : dav.IncrementalWebDav.parseIndex(jsonDecode(last));
    final result = await dav.IncrementalWebDav(transport).sync(
      local: local,
      protected: protected,
      baseline: previous,
      readAttachment: (hash) async {
        final ref = readSources[hash];
        final data = ref?.$2 ??
            (ref?.$1 == null ? null : await attachments.readBase64(ref!.$1!));
        if (data == null) {
          throw const FileSystemException('Attachment not available locally.');
        }
        return base64Decode(data);
      },
    );
    if (result.notes.isNotEmpty || result.folders.isNotEmpty) {
      await merge({
        'format': 'folio',
        'version': 1,
        'notes': result.notes,
        'folders': result.folders,
      }, webDavExpected: local);
    }
    // Preserve the old baseline for any record edited while network IO was
    // pending. The next sync can then detect and merge both edits correctly.
    void retainPrevious(String id) {
      final old = previous[id];
      if (old == null) {
        result.baseline.remove(id);
      } else {
        result.baseline[id] = old;
      }
    }

    for (final incoming in result.notes) {
      final id = incoming['id'];
      final n = notes.where((n) => n.id == id).firstOrNull;
      if (n == null ||
          n.locked ||
          !dav.sameDav(dav.portableNote(n.json()), dav.portableNote(incoming))) {
        retainPrevious('n:$id');
      }
    }
    for (final incoming in result.folders) {
      final id = incoming['id'];
      final f = folders.where((f) => f.id == id).firstOrNull;
      if (!dav.sameDav(f?.json(), incoming)) retainPrevious('f:$id');
    }
    await saveCollaborationState(key, jsonEncode(result.baseline));
  }

  Future<void> sync(String endpoint, String user, String password) async {
    if(mangoDriveQaMode)throw StateError('WebDAV is disabled in the isolated test build.');
    if (_updateHandoff || syncing) return;
    if ((syncProviderChoicePending && !_connectingWebDav) ||
        (syncProvider!='webdav' && !_connectingWebDav) ||
        _connectingGoogleDrive || _switchingSyncProvider) {
      throw StateError(t('WebDAV is not the active sync provider.',
          'WebDAV не является активным способом синхронизации.'));
    }
    if (_webDavCoolingDown) {
      throw StateError(t(
        'WebDAV is temporarily rate limited. Try again after $_webDavRetryAt.',
        'WebDAV временно ограничил запросы. Повторите после $_webDavRetryAt.',
      ));
    }
    final normalized = normalizeWebDavEndpoint(endpoint, user);
    final uri = Uri.parse(normalized);
    if (uri.scheme != 'https' || !uri.hasAuthority) {
      throw const FormatException('Use a complete HTTPS WebDAV file URL.');
    }
    final localRevision = _localWebDavRevision;
    syncing = true;
    notifyListeners();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      await flush();
      if (saveFailed) {
        throw StateError(t(
          'Retry saving locally before syncing.',
          'Сначала повторите сохранение на устройстве.',
        ));
      }
      final auth = 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
      if (isIncrementalWebDavEndpoint(normalized)) {
        await _syncV2(uri, user, dav.DavTransport(client, auth, uri));
        _syncedWebDavRevision = localRevision;
        lastSyncedAt = DateTime.now().millisecondsSinceEpoch;
        lastSyncError = '';
        _webDavAuthPaused = false;
        return;
      }
      for (final n in notes.where((x) => !x.locked && !x.purged)) {
        await _hydrateAttachments(n);
      }
      final get = await client.getUrl(uri).timeout(const Duration(seconds: 25));
      get.headers.set('Authorization', auth);
      final response = await get.close().timeout(const Duration(seconds: 25));
      String? etag;
      bool remoteExisted = false;
      if (response.statusCode == 200) {
        remoteExisted = true;
        etag = response.headers.value('etag');
        final text = await utf8.decoder
            .bind(response)
            .join()
            .timeout(const Duration(seconds: 25));
        final trimmed = text.trim();
        if (!trimmed.startsWith('{')) {
          throw FormatException(
            t(
              'The URL points to a WebDAV folder or non-backup page instead of a sync file.',
              'Указанная ссылка ведёт на папку WebDAV, а не на файл синхронизации.',
            ),
          );
        }
        await merge(Map<String, dynamic>.from(jsonDecode(trimmed)));
      } else if (response.statusCode == 404 || response.statusCode == 409) {
        await response.drain();
      } else {
        await response.drain();
        throw _webDavStatus(response, 'read');
      }
      final payload = jsonEncode(bundle());
      Future<HttpClientResponse> sendPut() async {
        final put = await client.putUrl(uri);
        put.headers.set('Authorization', auth);
        put.headers.contentType = ContentType.json;
        if (etag != null && etag.isNotEmpty) {
          put.headers.set('If-Match', etag);
        } else if (!remoteExisted) {
          // Only assert non-existence when GET returned 404; avoids false HTTP 412
          // on WebDAV servers that return 200 without an ETag header.
          put.headers.set('If-None-Match', '*');
        }
        put.write(payload);
        return await put.close().timeout(const Duration(seconds: 25));
      }

      var sent = await sendPut();
      await sent.drain();
      if (sent.statusCode == 409 || (!remoteExisted && sent.statusCode == 404)) {
        // Parent folder (e.g. MANGOnotes/) doesn't exist yet on Nextcloud — create it via MKCOL and retry!
        await _ensureRemoteParentFolder(client, uri, auth);
        sent = await sendPut();
        await sent.drain();
      }
      if (sent.statusCode < 200 || sent.statusCode >= 300) {
        if (sent.statusCode != 412) throw _webDavStatus(sent, 'write');
        throw HttpException(
          sent.statusCode == 412
              ? t(
                  'The remote file changed. Sync again to merge it safely.',
                  'Файл на сервере изменился. Повторите синхронизацию для слияния.',
                )
              : _webDavStatus(sent, 'write').message,
        );
      }
      _syncedWebDavRevision = localRevision;
      lastSyncedAt = DateTime.now().millisecondsSinceEpoch;
      lastSyncError = '';
      _webDavAuthPaused = false;
    } catch (e) {
      if (e is dav.DavException) {
        if (e.status == 401 || e.status == 403) _webDavAuthPaused = true;
        if (e.retryAfter != null) _webDavRetryAt = e.retryAfter;
      }
      lastSyncError = e.toString();
      rethrow;
    } finally {
      client.close(force: true);
      syncing = false;
      notifyListeners();
      if (!_connectingWebDav) _resumePendingWebDavSync();
    }
  }

  void _resumePendingWebDavSync() {
    if (!_updateHandoff && _pendingEditSync && activeSyncOnEdit && hasActiveSyncConfig &&
        !changingSyncProvider) {
      _pendingEditSync = false;
      _editSyncTimer?.cancel();
      _editSyncTimer = Timer(const Duration(milliseconds: 800), syncSilent);
    }
  }

  /// True when edits are queued for an upcoming background WebDAV sync.
  bool get syncPending =>
      (_editSyncTimer?.isActive ?? false) || _pendingEditSync;

  /// Runs a non-intrusive background WebDAV sync using saved credentials.
  Future<void> syncSilent() async {
    if (_updateHandoff || !hasActiveSyncConfig ||
        (syncProvider=='webdav' && (_webDavAuthPaused || _webDavCoolingDown)) ||
        (syncProvider=='googleDrive' && (_driveAuthPaused ||
            (_driveRetryAt?.isAfter(DateTime.now())??false)))) return;
    if (syncing || changingSyncProvider) {
      _pendingEditSync = true;
      return;
    }
    try {
      await this.syncActiveProvider();
    } catch (e) {
      lastSyncError = e.toString();
      notifyListeners();
    }
  }

  void _scheduleEditSync() {
    if (_applyingRemoteMerge || !hasActiveSyncConfig) return;
    _localWebDavRevision++;
    if (!activeSyncOnEdit) return;
    if (_updateHandoff) { _pendingEditSync = true; return; }
    final wasPending = _editSyncTimer?.isActive ?? false;
    _editSyncTimer?.cancel();
    _editSyncTimer = Timer(const Duration(milliseconds: 2500), syncSilent);
    if (!wasPending) notifyListeners();
  }

  void autoSync(String endpoint, String user, String password) {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 2), (_) async {
      if (_updateHandoff || syncProviderChoicePending || syncProvider!='webdav' || changingSyncProvider ||
          _webDavAuthPaused || _webDavCoolingDown) return;
      try {
        await sync(endpoint, user, password);
      } catch (e) {
        lastSyncError = e.toString();
        notifyListeners();
      }
    });
  }

  void stopSync() {
    _timer?.cancel();
    _timer = null;
    _editSyncTimer?.cancel();
    _editSyncTimer = null;
  }

  @override
  void dispose() {
    _noteSearchIndex.clear();
    _openedTimer?.cancel();
    _pendingOpened.clear();
    _timer?.cancel();
    _editSyncTimer?.cancel();
    db.close();
    super.dispose();
  }
}
