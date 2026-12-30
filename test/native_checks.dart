import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/main.dart' as app;
import '../lib/database.dart';
import '../lib/data/attachment_store.dart';
import '../lib/data/tinyasr_engine.dart';
import '../lib/data/tinyasr_model.dart';
import '../lib/data/image_cache.dart';
import '../lib/data/smart_folder_rules.dart';
import '../lib/data/note_grouping.dart';
import '../lib/library.dart';
import '../lib/models.dart';
import '../lib/editor.dart';
import '../lib/drawing.dart';
import '../lib/editor/link_utils.dart';
import '../lib/editor/list_table_utils.dart';
import '../lib/editor/rich_text_utils.dart';
import '../lib/editor/table_block.dart';
import '../lib/io/markdown_importer.dart';
import '../lib/io/note_exporter.dart';
import '../lib/platform.dart';
import '../lib/ui/link_dialog.dart';
import '../lib/ui/smart_folder_dialog.dart';
import '../lib/ui/tag_pill.dart';
import '../lib/ui/theme.dart';

// Exercise the real DPAPI and SQLite paths without requiring interactive Hello.
class _StorageFixture extends Library {
  @override
  Future<bool> verifyIdentity() async => true;
}

/// Runs inside the real Flutter Windows engine. Test fixtures never enter the
/// normal library. Assertions throw in both product and debug compilation.
void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (args.contains('--qa-crash-writer') ||
      args.contains('--qa-concurrent-writer')) {
    final targetDir = args[args.indexOf('--data-dir') + 1];
    final isCrash = args.contains('--qa-crash-writer');
    final helperDb = NoteDatabase();
    await helperDb.open(targetDir);
    final helperStore = AttachmentStore(targetDir);
    await helperDb.execute('BEGIN IMMEDIATE');
    final meta = await helperStore.saveBase64(
      noteId: isCrash ? 'crash-note' : 'concurrent-note',
      name: isCrash ? 'orphan.bin' : 'live.bin',
      base64Data: base64Encode(
        utf8.encode(isCrash ? 'uncommitted-orphan' : 'concurrent-committed'),
      ),
    );
    String? tmpRel;
    if (isCrash) {
      tmpRel = 'attachments/${uid()}.bin.tmp';
      await File('$targetDir/$tmpRel').writeAsBytes([9, 8, 7], flush: true);
    }
    await helperDb.execute(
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
    final markerName = isCrash ? 'crash-ready.txt' : 'concurrent-ready.txt';
    final markerTmp = File('$targetDir/$markerName.tmp');
    await markerTmp.writeAsString(
      isCrash ? '${meta.relPath}\n$tmpRel' : meta.relPath,
      flush: true,
    );
    await markerTmp.rename('$targetDir/$markerName');
    if (isCrash) {
      // Hold uncommitted transaction open until the parent force-kills this process.
      await Future<void>.delayed(const Duration(seconds: 60));
      helperDb.close();
      exit(0);
    } else {
      // Hold the write lock briefly while the parent opens the library, then commit.
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await helperDb.execute('COMMIT');
      helperDb.close();
      exit(0);
    }
  }
  final path = args[args.indexOf('--data-dir') + 1];
  final reports = <String>[];
  final failures = <String>[];
  final errors = <String>[];
  FlutterError.onError = (details) {
    errors.add('${details.exception}\n${details.stack}');
  };
  final lib = Library();
  void check(bool result, String label) {
    if (!result) throw StateError(label);
    reports.add(label);
  }

  try {
    await lib.open(directory: path);
    check(lib.notes.isEmpty, 'Fresh library contains no sample notes');
    if (Platform.environment['MANGO_TINYASR_QA'] == 'true') {
      final model = TinyAsrModels(path);
      final modelSource = Platform.environment['MANGO_TINYASR_QA_MODELS'];
      if (modelSource != null && modelSource.isNotEmpty) {
        await model.directory.create(recursive: true);
        for (final spec in TinyAsrModels.specs) {
          await File('$modelSource/${spec.name}').copy('${model.directory.path}/${spec.name}');
        }
      }
      final firstUse = modelSource == null || modelSource.isEmpty;
      check(await model.ready() == !firstUse, 'TinyASR initial model state is correct');
      final fixture = Platform.environment['MANGO_TINYASR_QA_AUDIO']!;
      final audio = base64Encode(await File(fixture).readAsBytes());
      final before = await File(fixture).readAsBytes();
      final stages = <String>[];
      bool confirmationCalled = false;
      final transcription = await TinyAsrRequest('qa-asr').run(
        locale: () => 'en', loadData: () async => audio,
        allowed: () => true,
        progress: (stage, _) => stages.add(stage),
        confirmDownload: () async { confirmationCalled = true; return firstUse; },
      );
      check(transcription.toLowerCase().contains('review the project notes') &&
          transcription.toLowerCase().contains('agree the schedule'),
          'Windows native M4A decoder and real TinyASR engine recognize the English fixture: $transcription');
      check(await model.ready(), 'TinyASR pinned expanded hashes verified');
      check(confirmationCalled == firstUse && stages.contains('decode') &&
          stages.contains('recognize') && stages.contains('download') == firstUse,
          'First-use consent/download is required only when model is missing');
      for (final (language, name, phrase) in [
        ('ru', 'tinyasr-russian.m4a', 'русский язык'),
        ('uk', 'tinyasr-ukrainian.m4a', 'книга фактів'),
      ]) {
        final file = File('${File(fixture).parent.path}/$name');
        final data = base64Encode(await file.readAsBytes());
        var asked = false;
        final result = await TinyAsrRequest('qa-asr-$language').run(
          locale: () => language, loadData: () async => data,
          allowed: () => true, progress: (stage, progress) {
            if (stage == 'download') throw StateError('Unexpected download');
          },
          confirmDownload: () async { asked = true; return false; },
        );
        check(!asked && result.toLowerCase().contains(phrase),
              'Installed TinyASR recognizes real $language speech, no model download: $result');
      }
      check(base64Encode(before) == base64Encode(await File(fixture).readAsBytes()) &&
          lib.notes.isEmpty, 'Transcription does not modify audio or note data');
      final scratch = Directory('$path/tinyasr-volatile');
      check(!await scratch.exists() || await scratch.list().isEmpty,
          'Native decoded scratch files released');
      var blocked = false;
      try {
        await TinyAsrRequest('qa-blocked').run(
          locale: () => 'ru', loadData: () async => throw StateError('must not read'),
          allowed: () => false,
          progress: (_, _) {}, confirmDownload: () async => false);
      } catch (_) { blocked = true; }
      check(blocked, 'Protected transcription fails closed');
    }
    final render =
        await Native.call('renderPdfPage', {
              'data': _onePagePdf(),
              'index': 0,
              'maxEdge': 160,
            })
            as Map<String, dynamic>;
    final png = base64Decode(render['data'] as String);
    check(
      render['pageCount'] == 1 &&
          png.length > 8 &&
          png.take(8).join(',') == '137,80,78,71,13,10,26,10',
      'Windows native PDF renderer opens a one-page fixture and returns a PNG',
    );
    var rejectsMissingPage = false;
    try {
      await Native.call('renderPdfPage', {
        'data': _onePagePdf(),
        'index': 1,
        'maxEdge': 160,
      });
    } catch (_) {
      rejectsMissingPage = true;
    }
    check(rejectsMissingPage, 'Native PDF renderer rejects unavailable pages');

    final voiceSession = <String, dynamic>{'session': 'qa-voice-no-microphone'};
    final voiceCapture = await Native.call('voiceCaptureStatus', voiceSession) as Map;
    final voicePlayback = await Native.call('voicePlaybackStatus', voiceSession) as Map;
    check(voiceCapture['recording'] == false && voiceCapture['ready'] == false &&
        voicePlayback['loaded'] == false,
        'Windows voice bridge starts idle without requesting microphone access');
    var rejectsInvalidAudio = false;
    try {
      await Native.call('voiceLoadPlayback', {...voiceSession, 'name': 'bad.wav', 'data': 'not-valid-base64?'});
    } catch (_) { rejectsInvalidAudio = true; }
    check(rejectsInvalidAudio, 'Windows voice bridge rejects invalid local audio data');
    await Native.call('voiceCancelCapture', voiceSession);
    await Native.call('voiceReleasePlayback', voiceSession);


    final parent = Folder(id: uid(), name: 'Research'),
        child = Folder(id: uid(), name: 'Field notes');
    child.parent = parent.id;
    lib.folders.addAll([parent, child]);
    await lib.folderSave(parent);
    await lib.folderSave(child);
    final note = lib.create(child.id);
    note.title = 'A quieter kind of workspace';
    note.tags = '#ideas #личное';
    note.pinned = true;
    note.blocks = [
      {
        'id': uid(),
        'type': 'text',
        'text': 'A place to think, collect and begin again.',
        'marks': <dynamic>[],
      },
      {
        'id': uid(),
        'type': 'check',
        'text': 'Leave space for a new idea',
        'done': false,
        'marks': <dynamic>[],
      },
      {
        'id': uid(),
        'type': 'table',
        'cells': [
          ['Focus', 'Next step'],
          ['Writing', 'Make time'],
        ],
      },
      {
        'id': uid(),
        'type': 'file',
        'name': 'test.pdf',
        'data': base64Encode(utf8.encode('%PDF-1.4\n%%EOF')),
      },
      {
        'id': uid(),
        'type': 'drawing',
        'strokes': [
          {
            'color': 0xffb88719,
            'width': 3.0,
            'points': [
              [.1, .4, .5],
              [.3, .25, .7],
              [.5, .4, 1.0],
              [.7, .3, .5],
            ],
          },
        ],
      },
    ];
    lib.changed(note);
    await lib.flush();
    check(lib.status.isEmpty, 'Automatic SQLite save succeeds');
    check(
      lib.visible(child.id, '').single.id == note.id,
      'Nested folder selects its own notes',
    );
    check(
      lib.visible('all', 'think begin').single.id == note.id,
      'Full-text search matches multiple body terms',
    );
    check(
      lib.visible('#личное', '').single.id == note.id,
      'Cyrillic tags are recognized',
    );
    check(
      lib.visible('pinned', '').single.id == note.id,
      'Pinned notes filter works',
    );
    final smart = Folder(id: uid(), name: 'With tasks', rule: 'checklist');
    lib.folders.add(smart);
    await lib.folderSave(smart);
    check(
      lib.visible(smart.id, '').single.id == note.id,
      'Smart folders select checklist notes',
    );
    check(
      lib.visible('attachments', '').single.id == note.id,
      'Attachment smart filter works',
    );
    final reopened = Library();
    await reopened.open(directory: path);
    final copy = reopened.notes.single;
    check(
      copy.title == note.title &&
          copy.blocks.length == 5 &&
          copy.blocks[2]['cells'][1][1] == 'Make time',
      'Notes, tables, files and strokes survive reopening',
    );
    check(
      copy.blocks[3]['data'] == null && copy.blocks[3]['relPath'] is String,
      'Reopening metadata does not inline managed attachment bytes',
    );
    await reopened.ensureNoteAttachmentsLoaded(copy, requireBytes: true);
    check(
      copy.blocks[3]['data'] == base64Encode(utf8.encode('%PDF-1.4\n%%EOF')) &&
          copy.blocks[3]['data'] == note.blocks[3]['data'],
      'Attachment bytes survive SQLite round-trip and on-demand loading',
    );
    check(
      reopened.schemaVersion == 2,
      'Database runs automatic migration to schema v2',
    );
    final rawNoteJson = (await reopened.db.query(
      "SELECT payload FROM records WHERE id='${note.id}'",
    )).single;
    final attRows = await reopened.db.query(
      "SELECT rel_path FROM attachments WHERE note_id='${note.id}'",
    );
    check(
      attRows.length == 1 &&
          File('$path/${attRows.single}').existsSync() &&
          !rawNoteJson.contains(note.blocks[3]['data'] as String),
      'Unprotected attachments are stored in managed files outside SQLite JSON',
    );
    reopened.dispose();

    final storage = _StorageFixture();
    final storagePath = '$path/storage-regression';
    await storage.open(directory: storagePath);
    final doc = storage.create();
    final fileBlock = {
      'type': 'file',
      'id': uid(),
      'data': 'AQI=',
      'name': 'bytes.bin',
    };
    doc.blocks = [Map<String, dynamic>.from(fileBlock)];
    storage.changed(doc);
    await storage.flush();
    final original = doc.blocks.single['relPath'] as String;
    await storage.db.execute(
      'CREATE TRIGGER reject_update BEFORE INSERT ON records '
      "BEGIN SELECT RAISE(FAIL,'Simulated full disk'); END",
    );
    bool protectFailed = false;
    try {
      await storage.protect(doc);
    } on StateError {
      protectFailed = true;
    }
    doc.blocks.single['data'] = 'AwQ=';
    storage.changed(doc);
    await storage.flush();
    final afterFailure = Library();
    await afterFailure.open(directory: storagePath);
    await afterFailure.ensureNoteAttachmentsLoaded(
      afterFailure.notes.single,
      requireBytes: true,
    );
    check(
      protectFailed &&
          !doc.locked &&
          !afterFailure.notes.single.locked &&
          afterFailure.notes.single.blocks.single['data'] == 'AQI=' &&
          await storage.attachments.readBase64(original) == 'AQI=',
      'Failed protection and same-length replacement preserve the original after reopening',
    );
    afterFailure.dispose();
    await storage.db.execute('DROP TRIGGER reject_update');
    await storage.retrySaving();
    final replacement = doc.blocks.single['relPath'] as String;
    check(
      await storage.attachments.readBase64(replacement) == 'AwQ=' &&
          !await storage.attachments.fileFor(original).exists(),
      'Same-length replacement persists new bytes and retires only the old version',
    );
    final imported = Note(
      id: uid(),
      blocks: [
        {'type': 'file', 'id': uid(), 'relPath': replacement},
      ],
    );
    var missingRejected = false;
    try {
      await storage.merge({
        'format': 'folio',
        'version': 1,
        'notes': [imported.json()],
        'folders': [],
      });
    } on FormatException {
      missingRejected = true;
    }
    check(
      missingRejected && storage.notes.length == 1,
      'Import cannot resolve an attachment using another note’s local reference',
    );
    await storage.protect(doc);
    final savedSecret = jsonDecode(
      (await storage.db.query(
        "SELECT payload FROM records WHERE id='${doc.id}'",
      )).single,
    );
    check(
      savedSecret['locked'] == true &&
          savedSecret['cipher'] != '' &&
          (savedSecret['blocks'] as List).isEmpty &&
          !await storage.attachments.fileFor(replacement).exists(),
      'Successful protection commits ciphertext and removes managed plaintext',
    );
    storage.dispose();

    final pendingPath = 'attachments/${uid()}.bin';
    await File('$storagePath/$pendingPath').writeAsBytes([1, 2]);
    final pendingDb = NoteDatabase();
    await pendingDb.open(storagePath);
    await pendingDb.execute(
      'INSERT INTO attachment_cleanup VALUES '
      '(${NoteDatabase.quote(pendingPath)})',
    );
    pendingDb.close();
    final recovered = Library();
    await recovered.open(directory: storagePath);
    check(
      recovered.notes.single.locked &&
          !await File('$storagePath/$pendingPath').exists() &&
          (await recovered.db.query(
            'SELECT rel_path FROM attachment_cleanup',
          )).isEmpty,
      'Reopening retries committed plaintext cleanup without removing the protected note',
    );
    recovered.dispose();

    // Real force-kill between attachment file creation and SQLite COMMIT
    final crashDir = '$path/crash-orphan';
    final crashSeed = Library();
    await crashSeed.open(directory: crashDir);
    final committedNote = crashSeed.create();
    committedNote.blocks = [
      {'type': 'file', 'id': uid(), 'data': 'Q1JB', 'name': 'committed.bin'},
    ];
    crashSeed.changed(committedNote);
    await crashSeed.flush();
    final committedRel = committedNote.blocks.single['relPath'] as String;
    crashSeed.dispose();

    Future<Process> spawnHelper(String flag) {
      final bundleIdx = args.indexOf('--bundle');
      final helperArgs = <String>[
        if (bundleIdx >= 0 && bundleIdx + 1 < args.length) ...[
          '--bundle',
          args[bundleIdx + 1],
        ],
        '--data-dir',
        crashDir,
        '--screenshot',
        '$crashDir/unused.png',
        '--qa',
        flag,
      ];
      return Process.start(Platform.resolvedExecutable, helperArgs);
    }

    Future<File> waitForMarker(String name) async {
      final marker = File('$crashDir/$name');
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (!await marker.exists()) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Timed out waiting for $name');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return marker;
    }

    final crashProc = await spawnHelper('--qa-crash-writer');
    late String orphanRel;
    late String orphanTmpRel;
    try {
      final marker = await waitForMarker('crash-ready.txt');
      final lines = (await marker.readAsString()).trim().split('\n');
      orphanRel = lines[0].trim();
      orphanTmpRel = lines[1].trim();
      check(
        await File('$crashDir/$orphanRel').exists() &&
            await File('$crashDir/$orphanTmpRel').exists(),
        'Crash writer created unregistered attachment and temp file before COMMIT',
      );
    } finally {
      crashProc.kill(ProcessSignal.sigkill);
      await crashProc.exitCode;
    }
    final afterKill = Library();
    await afterKill.open(directory: crashDir);
    await afterKill.ensureNoteAttachmentsLoaded(
      afterKill.notes.single,
      requireBytes: true,
    );
    final integrity = await afterKill.db.query('PRAGMA integrity_check');
    check(
      afterKill.notes.length == 1 &&
          afterKill.notes.single.blocks.single['data'] == 'Q1JB' &&
          await File('$crashDir/$committedRel').exists() &&
          !await File('$crashDir/$orphanRel').exists() &&
          !await File('$crashDir/$orphanTmpRel').exists() &&
          integrity.single == 'ok',
      'Reopening after forced process kill removes unregistered attachment and temp files while keeping committed data',
    );
    afterKill.dispose();

    final concurrentProc = await spawnHelper('--qa-concurrent-writer');
    late String liveRel;
    try {
      final marker = await waitForMarker('concurrent-ready.txt');
      liveRel = (await marker.readAsString()).trim();
      final concurrentLib = Library();
      await concurrentLib.open(directory: crashDir);
      final exitCode = await concurrentProc.exitCode;
      check(
        exitCode == 0 &&
            await File('$crashDir/$liveRel').exists() &&
            await File('$crashDir/$committedRel').exists(),
        'Concurrent writer lock prevents startup sweep from deleting an in-flight committed attachment',
      );
      concurrentLib.dispose();
    } catch (_) {
      concurrentProc.kill(ProcessSignal.sigkill);
      await concurrentProc.exitCode;
      rethrow;
    }

    // --- Stage 2: Legacy v0->v2 migration with safety backup ---
    final legacyDir = '$path/legacy-v0';
    final legacyDb = NoteDatabase();
    await legacyDb.open(legacyDir);
    final legacyPdfB64 = base64Encode(utf8.encode('%PDF-1.7\nlegacy\n%%EOF'));
    await legacyDb.put('legacy-note-1', 'note', {
      'id': 'legacy-note-1',
      'folder': 'notes',
      'title': 'Legacy Note',
      'tags': '',
      'pinned': false,
      'locked': false,
      'cipher': '',
      'purged': false,
      'created': 1700000000000,
      'updated': 1700000000000,
      'blocks': [
        {
          'id': 'blk-1',
          'type': 'file',
          'name': 'legacy.pdf',
          'data': legacyPdfB64,
        },
      ],
    });
    legacyDb.close();
    final migratedLib = Library();
    await migratedLib.open(directory: legacyDir);
    final migratedNote = migratedLib.notes.firstWhere(
      (x) => x.id == 'legacy-note-1',
    );
    await migratedLib.ensureNoteAttachmentsLoaded(
      migratedNote,
      requireBytes: true,
    );
    final migratedRaw = (await migratedLib.db.query(
      "SELECT payload FROM records WHERE id='legacy-note-1'",
    )).single;
    check(
      migratedLib.schemaVersion == 2 &&
          File('$legacyDir/folio.sqlite.bak-v0').existsSync() &&
          migratedNote.blocks.first['data'] == legacyPdfB64 &&
          !migratedRaw.contains(legacyPdfB64),
      'Legacy v0 database backs up and migrates inline attachments without data loss',
    );
    migratedLib.dispose();
    final recoveryDir = Directory('$legacyDir/restored');
    await recoveryDir.create();
    await File(
      '$legacyDir/folio.sqlite.bak-v0',
    ).copy('${recoveryDir.path}/folio.sqlite');
    final recoveryDb = NoteDatabase();
    await recoveryDb.open(recoveryDir.path);
    final legacyRecord = jsonDecode(
      (await recoveryDb.query(
        "SELECT payload FROM records WHERE id='legacy-note-1'",
      )).single,
    );
    check(
      (await recoveryDb.query('PRAGMA integrity_check')).single == 'ok' &&
          legacyRecord['blocks'][0]['data'] == legacyPdfB64,
      'Migration snapshot restores the original note and inline bytes independently',
    );
    recoveryDb.close();

    // --- Stage 2: First-line title, copy, recent notes, system folders, folder move/reorder, per-folder sort, bulk ops ---
    final stage2Dir = '$path/stage2-unit';
    final s2 = Library();
    await s2.open(directory: stage2Dir);
    final firstLineNote = s2.create();
    firstLineNote.blocks = [
      {
        'id': uid(),
        'type': 'text',
        'text': 'Auto title from first line\nBody preview line',
        'marks': <dynamic>[],
      },
    ];
    check(
      firstLineNote.effectiveTitle == 'Auto title from first line' &&
          firstLineNote.previewText == 'Body preview line',
      'Empty-title note derives its title from the first line',
    );

    final fAlpha = Folder(id: uid(), name: 'Alpha', order: 1);
    final fBeta = Folder(id: uid(), name: 'Beta', order: 2);
    s2.folders.addAll([fAlpha, fBeta]);
    await s2.folderSave(fAlpha);
    await s2.folderSave(fBeta);
    final movedChild = await s2.moveFolder(fBeta, newParentId: fAlpha.id);
    final blockedCycle = await s2.moveFolder(fAlpha, newParentId: fBeta.id);
    check(
      movedChild && fBeta.parent == fAlpha.id && !blockedCycle,
      'Folders support reparenting and prevent cyclic nesting',
    );
    await s2.moveFolder(fBeta, newParentId: null);
    final reordered = await s2.moveFolderToPosition(
      fBeta,
      parentId: null,
      targetIndex: 0,
    );
    final rootOrder = s2
        .childFolders(null)
        .where((f) => f.id != 'notes')
        .map((f) => f.id)
        .toList();
    check(
      reordered && rootOrder.first == fBeta.id,
      'Sibling folders can be reordered persistently',
    );

    final qNote = s2.create(SystemFolders.quickNotes);
    final iNote = s2.create(SystemFolders.imported);
    check(
      !s2.hasCallRecordings &&
          s2.visible(SystemFolders.quickNotes, '').single.id == qNote.id &&
          s2.visible(SystemFolders.imported, '').single.id == iNote.id,
      'System folders isolate Quick and Imported notes; Call Recordings stays hidden when empty',
    );
    final callNote = s2.create(SystemFolders.callRecordings);
    check(
      s2.hasCallRecordings &&
          s2.visible(SystemFolders.callRecordings, '').single.id == callNote.id,
      'Call Recordings system folder appears automatically when recordings exist',
    );

    final nA = s2.create(fAlpha.id)..title = 'Zebra';
    nA.created = 1000;
    nA.updated = 2000;
    s2.changed(nA);
    final nB = s2.create(fAlpha.id)..title = 'Apple';
    nB.created = 3000;
    nB.updated = 1000;
    s2.changed(nB);
    await s2.setSortForView(fAlpha.id, by: 'title', asc: true);
    final ascTitles = s2.visible(fAlpha.id, '').map((x) => x.title).toList();
    await s2.setSortForView(fAlpha.id, by: 'title', asc: false);
    final descTitles = s2.visible(fAlpha.id, '').map((x) => x.title).toList();
    check(
      ascTitles.first == 'Apple' && descTitles.first == 'Zebra',
      'Per-folder sorting supports ascending and descending order independently',
    );

    final copied = s2.copyNote(nA, targetFolder: fBeta.id);
    check(
      copied.id != nA.id &&
          copied.folder == fBeta.id &&
          copied.title == 'Zebra',
      'Copying a note creates an independent note in the target folder',
    );
    s2.bulkPin([nA, nB], true);
    s2.bulkMove([nA, nB], fBeta.id);
    check(
      nA.pinned && nB.pinned && nA.folder == fBeta.id && nB.folder == fBeta.id,
      'Bulk pin and bulk move update multiple notes at once',
    );
    s2.bulkTrash([nA, nB]);
    check(
      s2.visible(SystemFolders.deleted, '').length == 2,
      'Bulk delete moves all selected notes to Recently Deleted',
    );
    s2.bulkRestore([nA, nB]);
    check(
      s2.visible(SystemFolders.deleted, '').isEmpty,
      'Bulk restore recovers all selected notes',
    );
    await s2.flush();
    s2.markOpened(copied);
    check(
      !s2.saving && s2.lastOpenedNoteId == copied.id,
      'Selecting a note updates history immediately without a foreground save',
    );
    await s2.flush();
    s2.dispose();
    final s2Reopened = Library();
    await s2Reopened.open(directory: stage2Dir);
    check(
      s2Reopened.visible(SystemFolders.recent, '').first.id == copied.id &&
          s2Reopened.effectiveSort(fAlpha.id).by == 'title' &&
          s2Reopened.effectiveSort(fAlpha.id).asc == false,
      'Recently opened order and per-folder sort settings survive reopening',
    );
    s2Reopened.dispose();
    final marks = MarkController('hello world', []);
    marks.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    marks.format('bold');
    check(
      marks.marks.single['s'] == 'bold',
      'Selected text receives bold formatting',
    );
    marks.value = const TextEditingValue(
      text: 'hello brave world',
      selection: TextSelection.collapsed(offset: 12),
    );
    check(
      marks.marks.single['b'] == 5,
      'Formatting remains attached through text insertion',
    );
    marks.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    marks.format('bold');
    check(marks.marks.isEmpty, 'Formatting can be toggled off');
    marks.dispose();
    final blank = MarkController('', []);
    blank.selection = const TextSelection.collapsed(offset: 0);
    blank.format('bold');
    blank.value = const TextEditingValue(
      text: 'Привет',
      selection: TextSelection.collapsed(offset: 6),
    );
    check(
      blank.marks.any((m) => m['s'] == 'bold' && m['a'] == 0 && m['b'] == 6),
      'Formatting selected before typing applies to Cyrillic input',
    );
    blank.value = const TextEditingValue(
      text: 'Привет!',
      selection: TextSelection.collapsed(offset: 7),
    );
    check(
      blank.marks.any((m) => m['s'] == 'bold' && m['b'] == 7),
      'Typing at the end of a formatted range retains its style',
    );
    blank.dispose();
    final toggle = MarkController('bold', [
      {'a': 0, 'b': 4, 's': 'bold'},
    ]);
    toggle.selection = const TextSelection.collapsed(offset: 4);
    toggle.format('bold');
    toggle.value = const TextEditingValue(
      text: 'bold plain',
      selection: TextSelection.collapsed(offset: 10),
    );
    check(
      toggle.marks.every((m) => m['b'] <= 4),
      'Turning bold off at the caret leaves subsequent text unformatted',
    );
    toggle.dispose();

    // --- Stage 3 user-feedback checks: toggle formatting ON/OFF at caret & on selection, heading toggle, tag colors ---
    final liveFmt = MarkController('Start ', []);
    liveFmt.selection = const TextSelection.collapsed(offset: 6);
    liveFmt.format('bold');
    liveFmt.restoreSelectionPreservingPending(
      const TextSelection.collapsed(offset: 6),
    );
    check(
      liveFmt.activeStyles().contains('bold'),
      'Enabling bold at caret preserves pending style across selection restore',
    );
    liveFmt.value = const TextEditingValue(
      text: 'Start bold',
      selection: TextSelection.collapsed(offset: 10),
    );
    liveFmt.format('bold');
    liveFmt.restoreSelectionPreservingPending(
      const TextSelection.collapsed(offset: 10),
    );
    check(
      !liveFmt.activeStyles().contains('bold'),
      'Clicking bold again at caret turns bold off for subsequent typing',
    );
    liveFmt.value = const TextEditingValue(
      text: 'Start bold plain',
      selection: TextSelection.collapsed(offset: 16),
    );
    check(
      liveFmt.marks.any(
            (m) => m['s'] == 'bold' && m['a'] == 6 && m['b'] == 10,
          ) &&
          liveFmt.marks.every((m) => (m['b'] as int) <= 10),
      'Subsequent text after toggling bold off stays plain while earlier text stays bold',
    );
    liveFmt.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    liveFmt.format('heading');
    check(
      liveFmt.marks.any((m) => m['s'] == 'heading'),
      'Heading style applies to selection',
    );
    liveFmt.format('heading');
    check(
      !liveFmt.marks.any((m) => m['s'] == 'heading'),
      'Clicking heading again toggles heading off back to normal text',
    );
    liveFmt.dispose();

    check(
      TagColors.accentFor('#ideas', dark: false) !=
          TagColors.accentFor('#личное', dark: false),
      'Different tags receive distinct deterministic pill colors',
    );

    // --- Stage 3 unit checks: 5 highlights, fonts/sizes/colors, clear, paste modes, typography, spellcheck, sections ---
    final rich = MarkController('Sample formatted paragraph', []);
    rich.selection = const TextSelection(baseOffset: 0, extentOffset: 6);
    rich.format('hl:pink');
    check(
      rich.marks.any((m) => m['s'] == 'hl:pink'),
      'Legacy pink highlight mark remains compatible',
    );
    rich.format('hl:blue');
    check(
      rich.marks.any((m) => m['s'] == 'hl:blue') &&
          !rich.marks.any((m) => m['s'] == 'hl:pink'),
      'Switching highlight color replaces previous highlight cleanly',
    );
    rich.format('font:Georgia');
    rich.format('size:20');
    rich.format('color:blue');
    check(
      rich.marks.any((m) => m['s'] == 'font:Georgia') &&
          rich.marks.any((m) => m['s'] == 'size:20') &&
          rich.marks.any((m) => m['s'] == 'color:blue'),
      'Font family, font size and text color marks apply to selection',
    );
    rich.clearFormatting();
    check(
      rich.marks.isEmpty,
      'Clear formatting removes all marks in selection',
    );
    // Paste modes: plain, original (HTML), match current style
    rich.value = const TextEditingValue(
      text: 'BoldWord',
      selection: TextSelection(baseOffset: 0, extentOffset: 8),
    );
    rich.format('bold');
    rich.selection = const TextSelection.collapsed(offset: 4);
    rich.insertTextWithMode('Plain');
    check(
      rich.text == 'BoldPlainWord' &&
          !rich.marks.any(
            (m) =>
                m['s'] == 'bold' &&
                (m['a'] as int) <= 4 &&
                (m['b'] as int) >= 9,
          ),
      'Paste without formatting strips inline styles on inserted text',
    );
    final htmlRoundTrip = RichClipboard.parseHtml(
      RichClipboard.toHtml('Hello', [
        {'a': 0, 'b': 5, 's': 'italic'},
      ]),
    );
    check(
      htmlRoundTrip.text == 'Hello' &&
          htmlRoundTrip.marks.any((m) => m['s'] == 'italic'),
      'Rich HTML clipboard round-trip preserves formatting marks',
    );
    rich.selection = const TextSelection.collapsed(offset: 2);
    rich.insertTextWithMode('X', matchCurrentStyle: true);
    check(
      rich.marks.any(
        (m) => m['s'] == 'bold' && (m['a'] as int) <= 2 && (m['b'] as int) >= 3,
      ),
      'Paste matching style inherits active formatting at caret',
    );
    rich.dispose();

    final typoDash = TextTransforms.apply(
      'Hello -- ',
      9,
      typography: true,
      autoCorrect: true,
      ru: false,
    );
    final typoEllipsis = TextTransforms.apply(
      'Wait...',
      7,
      typography: true,
      autoCorrect: true,
      ru: false,
    );
    final typoAutoEn = TextTransforms.apply(
      'teh ',
      4,
      typography: true,
      autoCorrect: true,
      ru: false,
    );
    final typoAutoRu = TextTransforms.apply(
      'привте ',
      7,
      typography: true,
      autoCorrect: true,
      ru: true,
    );
    check(
      typoDash?.text == 'Hello — ' &&
          typoEllipsis?.text == 'Wait…' &&
          typoAutoEn?.text == 'the ' &&
          typoAutoRu?.text == 'привет ',
      'Typographic replacements and EN/RU auto-correction work deterministically',
    );

    final spellRes = await Native.spellCheck(
      'This is a wrngword test',
      lang: 'en-US',
    );
    await lib.addDictionaryWord('wrngword');
    final spellAfterDict = await Native.spellCheck(
      'This is a wrngword test',
      lang: 'en-US',
      dictionary: lib.customDictionary,
    );
    check(
      spellAfterDict.every((i) => i['word'] != 'wrngword') &&
          spellRes.length >= spellAfterDict.length,
      'Windows SpellCheck API responds and respects custom dictionary words',
    );
    await lib.removeDictionaryWord('wrngword');

    final secBlocks = <Map<String, dynamic>>[
      {
        'id': 'h1',
        'type': 'text',
        'text': 'Main Section',
        'marks': [
          {'a': 0, 'b': 12, 's': 'heading'},
        ],
        'collapsed': false,
      },
      {
        'id': 'h2',
        'type': 'text',
        'text': 'Sub Section',
        'marks': [
          {'a': 0, 'b': 11, 's': 'subheading'},
        ],
        'collapsed': true,
      },
      {'id': 'p1', 'type': 'text', 'text': 'Nested body', 'marks': <dynamic>[]},
      {
        'id': 'h1b',
        'type': 'text',
        'text': 'Next Main Section',
        'marks': [
          {'a': 0, 'b': 17, 's': 'heading'},
        ],
      },
    ];
    final subCollapsed = SectionTree.compute(secBlocks);
    secBlocks[0]['collapsed'] = true;
    final topCollapsed = SectionTree.compute(secBlocks);
    check(
      subCollapsed.hiddenIds.contains('p1') &&
          !subCollapsed.hiddenIds.contains('h2') &&
          topCollapsed.hiddenIds.contains('h2') &&
          topCollapsed.hiddenIds.contains('p1') &&
          !topCollapsed.hiddenIds.contains('h1b'),
      'Collapsible section tree supports nested headings and subheadings',
    );
    await lib.db.execute(
      "CREATE TRIGGER test_write_failure BEFORE INSERT ON records BEGIN SELECT RAISE(FAIL,'Simulated write failure'); END",
    );
    lib.changed(note);
    await lib.flush();
    check(
      lib.saveFailed && !lib.saving && lib.status.isNotEmpty,
      'A failed SQLite write is surfaced instead of reporting saved',
    );
    await lib.db.execute('DROP TRIGGER test_write_failure');
    await lib.retrySaving();
    check(
      !lib.saveFailed && lib.status.isEmpty && !lib.saving,
      'Retry saving persists the current library after a failed write',
    );
    lib.trash(note);
    check(
      lib.visible('all', '').isEmpty &&
          lib.visible('deleted', '').single.id == note.id,
      'Deleted notes leave the library and enter recovery',
    );
    lib.restore(note);
    check(
      lib.visible('deleted', '').isEmpty && lib.visible('all', '').length == 1,
      'Restore returns a deleted note',
    );
    final remote = Note.from(note.json());
    remote.updated = note.updated + 100;
    remote.title = 'Merged edit';
    await lib.merge({
      'format': 'folio',
      'version': 1,
      'notes': [remote.json()],
      'folders': [],
    });
    check(
      lib.notes.single.title == 'Merged edit',
      'A newer synchronized edit merges',
    );
    final older = Note.from(note.json());
    older.updated = 1;
    older.title = 'Outdated';
    await lib.merge({
      'format': 'folio',
      'version': 1,
      'notes': [older.json()],
      'folders': [],
    });
    check(
      lib.notes.single.title == 'Merged edit',
      'An older synchronized edit cannot overwrite a newer one',
    );
    await lib.removeFolder(smart);
    check(
      lib.notes.length == 1 && !lib.notes.single.purged,
      'Removing a smart folder preserves notes',
    );
    await lib.removeFolder(parent);
    check(
      lib.notes.single.folder == 'notes' && child.removed,
      'Removing a parent moves notes and removes nested folders',
    );
    final disposable = lib.create();
    lib.trash(disposable);
    await lib.purge(disposable);
    check(
      lib.visible('all', '').length == 1 && lib.visible('deleted', '').isEmpty,
      'Permanent deletion retains only a synchronization tombstone',
    );
    bool rejected = false;
    try {
      await lib.merge({'format': 'wrong'});
    } catch (_) {
      rejected = true;
    }
    check(rejected, 'Invalid backup is rejected before changing the library');
    final availability = await Native.call('authAvailability');
    check(
      availability is int && availability >= 0,
      'Windows Hello availability API responds (status $availability)',
    );
    final cipher = await Native.protect('Secret text and attachment bytes');
    check(
      !cipher.contains('Secret text'),
      'Native protection returns an encrypted payload',
    );
    final secret = Note(id: uid(), locked: true, cipher: cipher);
    lib.notes.add(secret);
    secret.pinned = true;
    lib.changed(secret);
    await lib.flush();
    lib.trash(secret);
    await lib.flush();
    final secretRecord = jsonDecode(
      (await lib.db.query(
        "SELECT payload FROM records WHERE id='${secret.id}'",
      )).single,
    );
    check(
      secretRecord['cipher'] == cipher &&
          (secretRecord['blocks'] as List).isEmpty,
      'Locked-note metadata changes preserve the encrypted content',
    );
    check(
      !jsonEncode(lib.bundle()).contains(cipher),
      'Protected notes stay out of synchronization bundles',
    );
    await lib.purge(secret);
    final expiry = Library();
    await expiry.open(directory: '$path/expiry');
    final expired = expiry.create();
    expired.deleted = DateTime.now()
        .subtract(const Duration(days: 31))
        .millisecondsSinceEpoch;
    expiry.changed(expired);
    await expiry.flush();
    expiry.dispose();
    final expiryRead = Library();
    await expiryRead.open(directory: '$path/expiry');
    check(
      expiryRead.notes.single.purged &&
          expiryRead.visible('deleted', '').isEmpty,
      'Notes older than 30 days expire on reopening',
    );
    expiryRead.dispose();
    bool insecure = false;
    try {
      await lib.sync('http://example.test/notes', 'user', 'password');
    } catch (_) {
      insecure = true;
    }
    check(
      insecure && !lib.syncing,
      'Sync rejects an insecure endpoint without changing notes',
    );
    final n = lib.notes.firstWhere((n) => !n.purged);
    n.title = 'A quieter kind of workspace';
    lib.changed(n);
    await lib.flush();
    runApp(app.Folio(lib: lib));
    final uiController = LiveWidgetController(WidgetsBinding.instance);
    await uiController.pump(const Duration(milliseconds: 500));
    await uiController.tap(find.text(n.title).first);
    await uiController.pump(const Duration(milliseconds: 350));
    check(
      find.byType(NoteEditor).evaluate().isNotEmpty,
      'Selecting a note opens the real editor',
    );
    final editor = uiController.state<NoteEditorState>(find.byType(NoteEditor));
    editor.title.text = 'Edited through the interface';
    final titleField = uiController.widget<TextField>(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller == editor.title,
      ),
    );
    titleField.onChanged!(editor.title.text);
    final body = n.blocks.first;
    final ctrl = editor.controller(body);
    ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 7);
    editor.active = ctrl;
    editor.activeId = body['id'];
    editor.format('heading');
    check(
      body['marks'].any((m) => m['s'] == 'heading'),
      'Heading formatting updates the saved document',
    );
    editor.format('italic');
    editor.format('underline');
    editor.format('highlight');
    await lib.flush();
    check(
      body['marks'].length == 4 && lib.status.isEmpty,
      'Italic, underline and highlight persist without save errors',
    );
    await uiController.tap(find.byType(Checkbox).first);
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks[1]['done'] == true,
      'Interactive checkbox toggles through pointer input',
    );
    editor.add('check');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.where((b) => b['type'] == 'check').length == 2,
      'Checklist toolbar adds an editable task',
    );
    editor.add('table');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.where((b) => b['type'] == 'table').length == 2,
      'Table toolbar adds an editable table',
    );
    Future<void> tableMenu(Map<String, dynamic> table, String value) async {
      final group = value.startsWith('select_') ? 'select'
          : ['bold','italic','align'].contains(value) ? 'format' : 'menu';
      final menu = find.byKey(ValueKey('tbl-$group-${table['id']}'));
      await uiController.ensureVisible(menu);
      await uiController.pump(const Duration(milliseconds: 100));
      await uiController.tap(menu);
      await uiController.pump(const Duration(milliseconds: 200));
      final item = find.byWidgetPredicate(
        (w) => w is PopupMenuItem<String> && w.value == value,
      );
      await uiController.ensureVisible(item);
      await uiController.tap(item);
      await uiController.pump(const Duration(milliseconds: 250));
    }
    Future<void> addTableAxis(Map<String, dynamic> table, String axis) async {
      final cell = find.byKey(ValueKey('${table['id']}-0-0'));
      await uiController.ensureVisible(cell);
      await uiController.tap(cell);
      await uiController.pump(const Duration(milliseconds: 120));
      final button = find.byKey(ValueKey('tbl-add-$axis-${table['id']}'));
      await uiController.ensureVisible(button);
      await uiController.tap(button);
      await uiController.pump(const Duration(milliseconds: 150));
    }
    await addTableAxis(n.blocks[2], 'row');
    check(
      (n.blocks[2]['cells'] as List).length == 3,
      'Table row control changes the document',
    );
    await addTableAxis(n.blocks[2], 'col');
    check(
      (n.blocks[2]['cells'] as List).every((r) => (r as List).length == 3),
      'Table column control changes every row',
    );
    final cell = uiController.widget<TextFormField>(
      find.byKey(ValueKey('${n.blocks[2]['id']}-1-1')),
    );
    cell.onChanged!('Проверено / Verified');
    await lib.flush();
    final cellRead = Library();
    await cellRead.open(directory: path);
    check(
      cellRead.notes.firstWhere((x) => x.id == n.id).blocks[2]['cells'][1][1] ==
          'Проверено / Verified',
      'Edited table cells persist after reopening SQLite',
    );
    cellRead.dispose();
    editor.add('text');
    await uiController.pump(const Duration(milliseconds: 150));
    final newText = n.blocks.last;
    final newController = editor.controller(newText);
    newController.value = const TextEditingValue(
      text: 'Undo this edit',
      selection: TextSelection.collapsed(offset: 14),
    );
    editor.undo();
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.last['text'] == '',
      'Undo restores the document before typing',
    );
    editor.redo();
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.last['text'] == 'Undo this edit',
      'Redo restores the typed document',
    );
    final restored = n.blocks.last;
    editor.active = editor.controller(restored);
    editor.activeId = restored['id'];
    editor.listStyle('bullet');
    editor.indent(1);
    check(
      restored['list'] == 'bullet' && restored['indent'] == 1,
      'Bulleted paragraphs and indentation update the document',
    );
    editor.continueList(restored, 'First\nSecond');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.last['text'] == 'Second' && n.blocks.last['list'] == 'bullet',
      'Return continues an editable list paragraph',
    );
    Future<void> tapEditorTool(String id) async {
      final tool = find.byKey(ValueKey(id));
      await uiController.ensureVisible(tool);
      await uiController.pump(const Duration(milliseconds: 100));
      await uiController.tap(tool);
      await uiController.pump(const Duration(milliseconds: 260));
    }

    await tapEditorTool('focus-format');
    check(
      find.byKey(const ValueKey('focus-style-heading')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('format-panel')).evaluate().isEmpty,
      'Aa opens only the compact style menu, not a second toolbar',
    );
    await uiController.tapAt(const Offset(5, 65));
    await uiController.pump(const Duration(milliseconds: 260));
    // --- Stage 3 UI checks: focus & selection preservation, 5 highlights, quote, divider, align, RTL, collapsible sections ---
    final liveBody = n.blocks.first;
    final liveCtrl = editor.controller(liveBody);
    final bodyFocus = editor.focus(liveBody['id']);
    bodyFocus.requestFocus();
    await uiController.pump(const Duration(milliseconds: 100));
    liveCtrl.selection = const TextSelection(baseOffset: 0, extentOffset: 7);
    editor.active = liveCtrl;
    editor.activeId = liveBody['id'];
    await tapEditorTool('focus-highlight');
    await tapEditorTool('btn-hl:purple');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      bodyFocus.hasFocus &&
          liveCtrl.selection.start == 0 &&
          liveCtrl.selection.end == 7 &&
          (liveBody['marks'] as List).any((m) => m['s'] == 'hl:purple'),
      'The highlight menu preserves editor focus and selection while applying 5-color highlights',
    );
    await tapEditorTool('focus-insert');
    await tapEditorTool('btn-quote');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      liveBody['quote'] == true &&
          find.byKey(ValueKey('quote-${liveBody['id']}')).evaluate().isNotEmpty,
      'Block quote style renders and persists on active paragraph',
    );
    editor.setAlignment('center');
    editor.toggleDirection();
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      liveBody['align'] == 'center' && liveBody['dir'] == 'rtl',
      'Paragraph alignment and text direction update and persist',
    );
    editor.setAlignment('left');
    editor.toggleDirection();
    await tapEditorTool('focus-insert');
    await tapEditorTool('btn-divider');
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      n.blocks.any((b) => b['type'] == 'divider'),
      'Divider line block inserts cleanly via the Insert menu',
    );
    await screenshot('$path/../stage3-formatting.png');
    // Test collapsible heading hover-reveal chevron in real UI + persistence across reopen
    final headingHover = find.byKey(
      ValueKey('heading-hover-${liveBody['id']}'),
    );
    final collapseBtn = find.byKey(ValueKey('collapse-${liveBody['id']}'));
    final beforeHoverDx = uiController
        .getTopLeft(find.byKey(ValueKey('quote-${liveBody['id']}')))
        .dx;
    final hoverGesture = await uiController.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await hoverGesture.addPointer(location: Offset.zero);
    await uiController.pump();
    await hoverGesture.moveTo(uiController.getCenter(headingHover));
    await uiController.pump(const Duration(milliseconds: 220));
    final afterHoverDx = uiController
        .getTopLeft(find.byKey(ValueKey('quote-${liveBody['id']}')))
        .dx;
    check(
      collapseBtn.evaluate().isNotEmpty &&
          (afterHoverDx - beforeHoverDx).abs() < 1,
      'Heading stays aligned when its collapse chevron appears on hover',
    );
    await uiController.tap(collapseBtn);
    await uiController.pump(const Duration(milliseconds: 150));
    await hoverGesture.moveTo(const Offset(5, 5));
    await hoverGesture.removePointer();
    await lib.flush();
    final collapseRead = Library();
    await collapseRead.open(directory: path);
    final persistedHeading = collapseRead.notes
        .firstWhere((x) => x.id == n.id)
        .blocks
        .firstWhere((b) => b['id'] == liveBody['id']);
    check(
      liveBody['collapsed'] == true &&
          persistedHeading['collapsed'] == true &&
          find.textContaining('hidden items').evaluate().isEmpty &&
          find.byType(Checkbox).evaluate().isEmpty &&
          n.plain.contains('Проверено / Verified'),
      'Collapsed section hides children without clutter text and persists across reopen',
    );
    collapseRead.dispose();
    // Expand back so subsequent checks (Checkbox, Drawing, Image) remain visible!
    await uiController.tap(collapseBtn);
    await uiController.pump(const Duration(milliseconds: 150));
    // Verify heading applies on FIRST click on a blank trailing line of a multi-line block
    final firstClickBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Intro line\n',
      'marks': <dynamic>[],
    };
    n.blocks.add(firstClickBlk);
    editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 150));
    final fcCtrl = editor.controller(firstClickBlk);
    fcCtrl.selection = const TextSelection.collapsed(offset: 11);
    editor.active = fcCtrl;
    editor.activeId = firstClickBlk['id'] as String;
    editor.format('heading');
    await uiController.pump(const Duration(milliseconds: 150));
    final splitHeadingCtrl = editor.active!;
    check(
      splitHeadingCtrl.activeStyles().contains('heading'),
      'Heading activates on the very first click even on a new blank line',
    );
    splitHeadingCtrl.value = const TextEditingValue(
      text: 'Instant Heading',
      selection: TextSelection.collapsed(offset: 15),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    final splitHeadingBlk = editor.activeBlock!;
    check(
      (splitHeadingBlk['marks'] as List).any((m) => m['s'] == 'heading'),
      'Typing immediately after first heading click produces heading text',
    );
    // Clean up temporary first-click heading blocks
    n.blocks.remove(splitHeadingBlk);
    n.blocks.remove(firstClickBlk);
    editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 150));
    // Verify multi-line heading block splits & collapses text beneath it cleanly!
    final mlHeading = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Multi-line Heading\nHidden detail line',
      'marks': [
        {'a': 0, 'b': 18, 's': 'heading'},
      ],
    };
    n.blocks.add(mlHeading);
    editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 150));
    editor.toggleCollapse(mlHeading);
    await uiController.pump(const Duration(milliseconds: 150));
    final mlTree = SectionTree.compute(n.blocks);
    final mlIdx = n.blocks.indexOf(mlHeading);
    final splitChild = mlIdx >= 0 && mlIdx + 1 < n.blocks.length
        ? n.blocks[mlIdx + 1]
        : null;
    check(
      mlHeading['text'] == 'Multi-line Heading' &&
          splitChild != null &&
          splitChild['text'] == 'Hidden detail line' &&
          mlTree.hiddenIds.contains(splitChild['id']),
      'Collapsing a multi-line heading splits and hides text below the heading',
    );
    // Clean up temporary test blocks
    n.blocks.remove(splitChild);
    n.blocks.remove(mlHeading);
    editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 150));
    final inspectorToggle = find.byKey(const ValueKey('inspector-toggle'));
    check(
      !lib.showOutline &&
          find.byKey(const ValueKey('focus-inspector')).evaluate().isEmpty,
      'Outline is closed by default in the three-column workspace',
    );
    if (inspectorToggle.evaluate().isNotEmpty) {
      if (find.byKey(const ValueKey('focus-inspector')).evaluate().isEmpty) {
        await uiController.tap(inspectorToggle);
        await uiController.pump(const Duration(milliseconds: 300));
      }
      check(
        find
                .byKey(const ValueKey('inspector-tag-#ideas'))
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(const ValueKey('inspector-add-tag'))
                .evaluate()
                .isNotEmpty,
        'Focus inspector displays note tags and an add-tag action',
      );
      await uiController.tap(inspectorToggle);
      await uiController.pump(const Duration(milliseconds: 300));
      check(
        find.byKey(const ValueKey('focus-inspector')).evaluate().isEmpty,
        'Focus inspector can be collapsed while editing',
      );
    }
    check(
      find.byKey(const ValueKey('sidebar-tag-#ideas')).evaluate().isNotEmpty &&
          find
              .byKey(const ValueKey('sidebar-tag-#личное'))
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const ValueKey('editor-tag-#ideas'))
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const ValueKey('editor-tag-#личное'))
              .evaluate()
              .isNotEmpty &&
          uiController
                  .getTopLeft(find.byKey(const ValueKey('editor-tag-input')))
                  .dx <
              uiController
                  .getTopLeft(find.byKey(const ValueKey('editor-tag-#ideas')))
                  .dx,
      'Sidebar and editor render multi-color oval tags with tag input anchored on the left',
    );
    check(
      find.byKey(const ValueKey('format-panel')).evaluate().isEmpty &&
          find.byKey(const ValueKey('focus-style-heading')).evaluate().isEmpty,
      'The editor stays in one row and no style menu remains open',
    );
    // Draw with actual pointer gestures inside the dialog.
    final drawing = n.blocks.firstWhere((b) => b['type'] == 'drawing');
    final draw = editor.draw(drawing);
    await uiController.pump(const Duration(milliseconds: 200));
    final canvas = find.descendant(
      of: find.byType(InkSheet),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is InkPainter,
      ),
    );
    await uiController.drag(canvas, const Offset(100, 50));
    await uiController.tap(find.text('Done').last);
    await draw;
    check(
      (drawing['strokes'] as List).length == 2,
      'Drawing dialog records pointer strokes',
    );
    final recorder = ui.PictureRecorder();
    final imageCanvas = Canvas(recorder);
    imageCanvas.drawRect(
      const Rect.fromLTWH(0, 0, 160, 100),
      Paint()..color = const Color(0xff9fceeb),
    );
    imageCanvas.drawCircle(
      const Offset(115, 28),
      16,
      Paint()..color = const Color(0xffffd60a),
    );
    final image = await recorder.endRecording().toImage(160, 100);
    final imageBytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final imageBlock = <String, dynamic>{
      'id': uid(),
      'type': 'file',
      'name': 'attachment-test.png',
      'data': base64Encode(imageBytes!.buffer.asUint8List()),
    };
    n.blocks.add(imageBlock);
    editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 200));
    final imageWidget = find.descendant(
      of: find.byKey(ValueKey(imageBlock['id'])),
      matching: find.byType(Image),
    );
    await uiController.ensureVisible(imageWidget);
    await uiController.pump(const Duration(milliseconds: 150));
    await uiController.tap(imageWidget);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      find.byType(InteractiveViewer).evaluate().isNotEmpty,
      'An image attachment opens the native zoomable preview',
    );
    await uiController.tap(find.byIcon(Icons.close).last);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      find.byType(InteractiveViewer).evaluate().isEmpty,
      'Image preview closes back to the editor',
    );
    // Verify image block shows clean rounded image with 3-dot menu (no filename tile) and cached provider
    final imgMenuFinder = find.byKey(ValueKey('img-menu-${imageBlock['id']}'));
    final p1 = ImageByteCache.providerFor(
      imageBlock['data'] as String,
      idHint: imageBlock['id'] as String,
    );
    final p2 = ImageByteCache.providerFor(
      imageBlock['data'] as String,
      idHint: imageBlock['id'] as String,
    );
    check(
      imgMenuFinder.evaluate().isNotEmpty &&
          find
              .descendant(
                of: find.byKey(ValueKey(imageBlock['id'])),
                matching: find.text(imageBlock['name'] as String),
              )
              .evaluate()
              .isEmpty &&
          identical(p1, p2),
      'Image block renders cleanly without filename bar, exposes 3-dot menu, and reuses cached MemoryImage',
    );
    // Verify Done / hide_keyboard toolbar button is removed
    check(
      find.byIcon(Icons.keyboard_hide_outlined).evaluate().isEmpty,
      'Desktop toolbar has no redundant Done (hide_keyboard) button',
    );
    // Verify bilingual spellcheck does not flag correct Russian under en-US or correct English under ru-RU
    final ruUnderEn = await Native.spellCheck(
      'Привет мир это правильный текст',
      lang: 'en-US',
    );
    final enUnderRu = await Native.spellCheck(
      'Hello world this is valid text',
      lang: 'ru-RU',
    );
    check(
      ruUnderEn.isEmpty && enUnderRu.isEmpty,
      'Spellcheck validates Russian and English per-script without false red underlines',
    );
    // Verify custom keyboard shortcuts persist across reopening
    await lib.setShortcut('newNote', 'Ctrl+Shift+M');
    final shortcutCheck = Library();
    await shortcutCheck.open(directory: path);
    check(
      shortcutCheck.shortcutFor('newNote') == 'Ctrl+Shift+M',
      'Custom keyboard shortcuts persist in SQLite settings',
    );
    shortcutCheck.dispose();
    await lib.resetShortcuts();
    // Verify table width resize updates colWidths cleanly (responsive default + persistent resize)
    final tblState = uiController.state<TableBlockWidgetState>(
      find.byType(TableBlockWidget).first,
    );
    tblState.resizeTableWidth(60);
    await uiController.pump(const Duration(milliseconds: 80));
    final firstAfterResize =
        ((tblState.widget.block['colWidths'] as List?)?.first as num?) ?? 0;
    tblState.resizeTableWidth(60);
    await uiController.pump(const Duration(milliseconds: 80));
    final resizedWidths = tblState.widget.block['colWidths'] as List?;
    check(
      resizedWidths != null &&
          resizedWidths.isNotEmpty &&
          firstAfterResize > 0 &&
          (resizedWidths.first as num) > firstAfterResize,
      'Table width resize updates persisted column widths',
    );
    tblState.resetTableWidths();
    // Verify default LinkDialogResult displayMode is compact
    check(
      const LinkDialogResult().displayMode == LinkDisplayMode.inline,
      'Links default to a single inline display mode',
    );
    await lib.flush();
    await uiController.pump(const Duration(milliseconds: 350));
    await screenshot('$path/../editor.png');
    // --- Stage 1: Windows UI shell, resizable panes, accents, toolbar, fullscreen, multi-window ---
    // Optional native QA stress viewport: exercise responsive divider limits on
    // a large monitor without changing the user or system display settings.
    final stressWidth = double.tryParse(Platform.environment['MANGO_STRESS_LAYOUT_WIDTH'] ?? '');
    if (stressWidth != null) {
      final stressDpr = View.of(uiController.element(find.byType(app.Home))).devicePixelRatio;
      await Native.call('testWindowSize', {
        'width': (stressWidth * stressDpr).round(),
        'height': (800 * stressDpr).round(),
      });
      await uiController.pump(const Duration(milliseconds: 350));
    }
    if (inspectorToggle.evaluate().isNotEmpty &&
        find.byKey(const ValueKey('focus-inspector')).evaluate().isEmpty) {
      await uiController.tap(inspectorToggle);
      await uiController.pump(const Duration(milliseconds: 300));
    }
    check(
      find.byKey(const ValueKey('focus-rail')).evaluate().isEmpty &&
          find.byKey(const ValueKey('folder-sidebar-toggle')).hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('close-inspector')).evaluate().isEmpty &&
          find.byKey(const ValueKey('focus-library')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('focus-notes-column')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('notes-compose')).hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('focus-inspector')).evaluate().isNotEmpty &&
          find.text('MANGOnotes').evaluate().isEmpty,
      'Folders, notes, compose and optional outline render without the removed chrome',
    );
    final focusModeButton = find.byKey(const ValueKey('workspace-focus-mode'));
    final editorBeforeFocus = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    await uiController.tap(focusModeButton);
    await uiController.pump(const Duration(milliseconds: 350));
    check(
      find
              .byKey(const ValueKey('folder-sidebar-toggle'))
              .hitTestable()
              .evaluate()
              .isEmpty &&
          find
              .byKey(const ValueKey('focus-library'))
              .hitTestable()
              .evaluate()
              .isEmpty &&
          find
               .byKey(const ValueKey('focus-notes-column'))
               .hitTestable()
               .evaluate()
               .isEmpty &&
          find
              .byKey(const ValueKey('focus-inspector'))
              .hitTestable()
              .evaluate()
              .isEmpty &&
          identical(
            uiController.state<NoteEditorState>(find.byType(NoteEditor)),
            editorBeforeFocus,
          ),
      'Concentration mode hides all side panels without recreating the selected editor',
    );
    await screenshot('$path/../concentration.png');
    await uiController.tap(focusModeButton);
    await uiController.pump(const Duration(milliseconds: 350));
    check(
      find
              .byKey(const ValueKey('focus-library'))
              .hitTestable()
              .evaluate()
              .isNotEmpty &&
          find
               .byKey(const ValueKey('focus-notes-column'))
               .hitTestable()
               .evaluate()
               .isNotEmpty &&
          find
              .byKey(const ValueKey('focus-inspector'))
              .hitTestable()
              .evaluate()
              .isNotEmpty &&
          identical(
            uiController.state<NoteEditorState>(find.byType(NoteEditor)),
            editorBeforeFocus,
          ),
      'Exiting concentration mode restores the previous panels and editor',
    );
    final densityRow = find.byKey(ValueKey('swipe-${n.id}'));
    final rowHeight = uiController.getSize(densityRow).height;
    await uiController.tap(find.byKey(const ValueKey('list-more-menu')));
    await uiController.pump(const Duration(milliseconds: 400));
    check(find.byKey(const ValueKey('list-density-compact')).evaluate().isEmpty &&
      find.byKey(const ValueKey('list-density-standard')).evaluate().isEmpty,
      'Obsolete note density choices are removed from the native list menu');
    final groupingDialog = find.byKey(const ValueKey('note-grouping-dialog'));
    check(groupingDialog.evaluate().length == 1 &&
      find.byKey(const ValueKey('list-grouping')).evaluate().isEmpty,
      'Desktop grouping button opens its dialog directly without an intermediate popup');
    Navigator.of(uiController.element(groupingDialog)).pop();
    await uiController.pump(const Duration(milliseconds: 180));
    await lib.preference('compactNoteList','true');
    await uiController.pump(const Duration(milliseconds: 220));
    await lib.flush();
    final densityRead = Library();
    await densityRead.open(directory: path);
    check(lib.compactNoteList && densityRead.compactNoteList &&
      uiController.getSize(densityRow).height==rowHeight,
      'Legacy compact preference is compatible but no longer changes list layout');
    densityRead.dispose();
    await lib.preference('compactNoteList','false');
    await uiController.pump(const Duration(milliseconds: 220));
    check(!lib.compactNoteList && uiController.getSize(densityRow).height==rowHeight,
      'Both legacy preference values use the same compact layout');
    check(
      find.byKey(const ValueKey('sidebar-divider')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('list-divider')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('inspector-divider')).evaluate().isNotEmpty,
      'Folders, notes and outline each have their own width divider',
    );
    final initialSidebarW = lib.sidebarWidth;
    await uiController.drag(
      find.byKey(const ValueKey('sidebar-divider')),
      const Offset(42, 0),
    );
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      lib.sidebarWidth > initialSidebarW + 20,
      'Dragging sidebar divider resizes the navigation pane',
    );
    // A docked outline consumes extra width. Close it before exercising the
    // independent notes divider so even a narrow CI monitor has room to drag.
    // Reopen it afterward to verify its own saved width was not overwritten.
    final initialOutlineW = lib.outlineWidth;
    await uiController.tap(inspectorToggle);
    await uiController.pump(const Duration(milliseconds: 300));
    check(
      !lib.showOutline &&
          find.byKey(const ValueKey('focus-inspector')).evaluate().isEmpty,
      'Outline can close independently before resizing notes',
    );
    final noteColumn = find.byKey(const ValueKey('focus-notes-column'));
    final initialNoteColumnW = uiController.getSize(noteColumn).width;
    final initialListW = lib.listWidth;
    final editorWidth = uiController.getSize(find.byType(NoteEditor)).width;
    // Negative drag is intentional when the responsive editor minimum
    // prevents growth; in either direction the actual column must move.
    final dx = editorWidth > 392 ? 36.0 : -36.0;
    await uiController.drag(
      find.byKey(const ValueKey('list-divider')),
      Offset(dx, 0),
    );
    await uiController.pump(const Duration(milliseconds: 220));
    final savedDelta = lib.listWidth - initialListW;
    final renderedDelta = uiController.getSize(noteColumn).width - initialNoteColumnW;
    check(
      savedDelta * dx > 12 * dx.abs() &&
          renderedDelta * dx > 12 * dx.abs() &&
          lib.outlineWidth == initialOutlineW,
      'Resizing notes does not overwrite the saved outline width',
    );
    await uiController.tap(inspectorToggle);
    await uiController.pump(const Duration(milliseconds: 300));
    check(
      lib.showOutline && lib.outlineWidth == initialOutlineW &&
          find.byKey(const ValueKey('focus-inspector')).evaluate().isNotEmpty,
      'Reopening outline restores its independent saved width',
    );
    await lib.flush();
    final layoutRead = Library();
    await layoutRead.open(directory: path);
    check(
      (layoutRead.sidebarWidth - lib.sidebarWidth).abs() < 1.5 &&
          (layoutRead.listWidth - lib.listWidth).abs() < 1.5 &&
          (layoutRead.outlineWidth - initialOutlineW).abs() < 1.5 &&
          layoutRead.showOutline,
      'Independent column widths and explicit outline visibility persist after reopening',
    );
    layoutRead.dispose();
    await lib.resetLayout();
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      lib.sidebarWidth == Library.defaultSidebarWidth &&
          lib.listWidth == Library.defaultListWidth &&
          lib.outlineWidth == Library.defaultOutlineWidth &&
          !lib.showOutline,
      'Reset layout restores default panel widths',
    );
    final libraryToggle = find.byKey(const ValueKey('folder-sidebar-toggle'));
    final libraryPane = find.byKey(const ValueKey('focus-library'));
    final leftHandle = uiController.getCenter(libraryToggle);
    final rightHandle = uiController.getCenter(inspectorToggle);
    check(
      (leftHandle.dy - rightHandle.dy).abs() < 1 &&
          leftHandle.dy > uiController.getCenter(focusModeButton).dy + 250,
      'The two sidebar chevrons align at the bottom of their panes',
    );
    await uiController.tap(libraryToggle);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      libraryPane.evaluate().isEmpty &&
          libraryToggle.hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('focus-notes-column')).evaluate().isNotEmpty,
      'Collapsing the folder column keeps notes/compose visible and folders reopenable',
    );
    await uiController.tap(libraryToggle);
    await uiController.pump(const Duration(milliseconds: 200));
    check(libraryPane.evaluate().isNotEmpty, 'Bottom chevron restores the library');
    final workspaceMenu = find.byKey(const ValueKey('workspace-more-menu'));
    await uiController.tap(workspaceMenu);
    await uiController.pump(const Duration(milliseconds: 250));
    final menuValues = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String>,
    ).evaluate().map((element) => (element.widget as PopupMenuItem<String>).value).toList();
    check(
      menuValues.length == 3 &&
          menuValues[0] == 'quick_note' &&
          menuValues[1] == 'join_collaboration' &&
          menuValues[2] == 'settings' &&
          find.byKey(const ValueKey('workspace-new-note')).evaluate().isEmpty &&
          find.byKey(const ValueKey('workspace-folders-visibility')).evaluate().isEmpty,
      'Windows workspace menu retains only Quick Note, shared note and Settings',
    );
    Navigator.of(uiController.element(find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String> && widget.value == 'settings',
    ))).pop();
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      libraryToggle.hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('notes-compose')).hitTestable().evaluate().isNotEmpty,
      'Independent folders and New Note controls remain available',
    );
    final globalTags = find.byKey(const ValueKey('global-tags-toggle'));
    await uiController.tap(globalTags);
    await uiController.pump(const Duration(milliseconds: 250));
    final tagsRead = Library();
    await tagsRead.open(directory: path);
    check(
      !lib.showGlobalTags &&
          !tagsRead.showGlobalTags &&
          globalTags.hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('sidebar-tag-#ideas')).evaluate().isEmpty,
      'Collapsing global tags leaves an accessible header and persists the setting',
    );
    tagsRead.dispose();
    await uiController.tap(globalTags);
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      lib.showGlobalTags &&
          find.byKey(const ValueKey('sidebar-tag-#ideas')).evaluate().isNotEmpty,
      'Global tags expand without hiding the note list',
    );
    await lib.preference('accent', 'blue');
    await uiController.pump(const Duration(milliseconds: 120));
    await uiController.pump(const Duration(milliseconds: 300));
    final accentCheck = Library();
    await accentCheck.open(directory: path);
    check(
      accentCheck.accent == 'blue' &&
          FolioTheme.resolveAccent(accentCheck.accent).id == 'blue',
      'Custom accent color persists in settings',
    );
    accentCheck.dispose();
    await screenshot('$path/../accent-cobalt.png');
    await lib.setCustomAccent(' 0033ff ');
    final customAccentRead = Library();
    await customAccentRead.open(directory: path);
    check(
      customAccentRead.accent == '#0033FF' && customAccentRead.customAccentHex == '#0033FF' &&
          FolioTheme.resolveAccent(customAccentRead.accent).seed == const Color(0xff0033ff),
      'User HEX accent persists and resolves on a fresh native library',
    );
    customAccentRead.dispose();
    await lib.preference('accent', 'blue');
    final presetAccentRead = Library();
    await presetAccentRead.open(directory: path);
    check(
      presetAccentRead.accent == 'blue' && presetAccentRead.customAccentHex == '#0033FF',
      'Returning to a preset retains the last custom HEX across native restart',
    );
    presetAccentRead.dispose();
    await lib.preference('accent', 'amber');
    await uiController.pump(const Duration(milliseconds: 120));
    await uiController.pump(const Duration(milliseconds: 300));
    check(
      find.byTooltip('Customize toolbar').evaluate().isEmpty,
      'Editor toolbar does not expose customization',
    );
    final winInfo = await Native.getWindowInfo();
    check(
      winInfo != null &&
          (winInfo['dpi'] as num) >= 96 &&
          (winInfo['monitorCount'] as num) >= 1,
      'Windows host reports DPI and multi-monitor metadata',
    );
    await Native.saveWindowState();
    check(
      File('$path/window-state.json').existsSync(),
      'Window position and dimensions persist to window-state.json',
    );
    final fsOn = await Native.toggleFullscreen(enabled: true);
    await uiController.pump(const Duration(milliseconds: 150));
    final fsInfoOn = await Native.getWindowInfo();
    check(
      fsOn && fsInfoOn?['fullscreen'] == true,
      'Fullscreen mode activates cleanly via native host',
    );
    final fsOff = await Native.toggleFullscreen(enabled: false);
    await uiController.pump(const Duration(milliseconds: 150));
    final fsInfoOff = await Native.getWindowInfo();
    check(
      !fsOff && fsInfoOff?['fullscreen'] == false,
      'Fullscreen mode exits and restores previous bounds',
    );
    final openCount = await Native.openNoteWindow(n.id, title: n.title);
    await uiController.pump(const Duration(milliseconds: 600));
    final openCountDup = await Native.openNoteWindow(n.id, title: n.title);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      openCount == 2 && openCountDup == 2,
      'Opening a note launches a secondary native window without duplicates',
    );
    final closedSecondary = await Native.closeNoteWindow(n.id);
    await uiController.pump(const Duration(milliseconds: 400));
    final afterCloseInfo = await Native.getWindowInfo();
    check(
      closedSecondary && afterCloseInfo?['windowCount'] == 1,
      'Secondary note window closes cleanly while keeping main window alive',
    );
    // --- Stage 2 UI checks: system folders, multi-select bar, full date groups ---
    check(
      find.text('Quick Notes').evaluate().isNotEmpty &&
          find.text('Recently Opened').evaluate().isNotEmpty &&
          find.text('Imported Notes').evaluate().isNotEmpty &&
          find.text('Call Recordings').evaluate().isEmpty,
      'Sidebar displays all required system folders and hides empty Call Recordings',
    );
    // Stage 6.2 checks: neutral non-yellow Settings/Dialog surfaces even with Amber accent,
    // decluttered top bars, and selection started directly from a note.
    final amberLight = FolioTheme.build(dark: false, accentId: 'amber');
    final amberDark = FolioTheme.build(dark: true, accentId: 'amber');
    check(
      amberLight.dialogTheme.backgroundColor == const Color(0xffffffff) &&
          amberLight.colorScheme.surfaceContainerHigh ==
              const Color(0xffffffff) &&
          amberLight.colorScheme.surfaceTint == Colors.transparent &&
          amberDark.dialogTheme.backgroundColor == const Color(0xff1f2022) &&
          amberDark.colorScheme.surfaceTint == Colors.transparent,
      'Settings and dialog surfaces stay neutral white/dark with zero yellow tint under Amber accent',
    );
    check(
      find.byKey(const ValueKey('toggle-select-mode')).evaluate().isEmpty &&
          find
              .byKey(const ValueKey('workspace-more-menu'))
              .evaluate()
              .isNotEmpty &&
          find.byKey(const ValueKey('list-more-menu')).evaluate().isNotEmpty,
      'Top bars retain their workspace menu and direct grouping button',
    );
    await uiController.tap(find.byKey(const ValueKey('list-more-menu')));
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      find.byKey(const ValueKey('menu-toggle-select-mode')).evaluate().isEmpty,
      'The direct grouping dialog does not have a multiselect command',
    );
    Navigator.of(uiController.element(find.byType(app.Home))).pop();
    await uiController.pump(const Duration(milliseconds: 250));
    await uiController.tap(
      find.text(n.title).first,
      buttons: kSecondaryMouseButton,
      kind: ui.PointerDeviceKind.mouse,
    );
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      find.byKey(const ValueKey('bulk-action-bar')).evaluate().isNotEmpty,
      'Multi-select mode shows the bulk operations bar when notes are selected',
    );
    await uiController.tap(
      find.descendant(
        of: find.byKey(const ValueKey('bulk-action-bar')),
        matching: find.byTooltip('Cancel'),
      ),
    );
    await uiController.pump(const Duration(milliseconds: 200));
    final nowDt = DateTime.now();
    final old30 = lib.create()
      ..title = 'Two weeks ago'
      ..updated = nowDt
          .subtract(const Duration(days: 15))
          .millisecondsSinceEpoch;
    final oldYear = lib.create()
      ..title = 'Last year archive'
      ..updated = DateTime(nowDt.year - 1, 6, 10).millisecondsSinceEpoch;
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      find.text('Previous 30 Days').evaluate().isNotEmpty &&
          find.text('${nowDt.year - 1}').evaluate().isNotEmpty,
      'Note list renders full date groups including Previous 30 Days and Years',
    );
    await screenshot('$path/../stage2-groups.png');
    await lib.purge(old30);
    await lib.purge(oldYear);
    await uiController.pump(const Duration(milliseconds: 150));
    // --- Stage 4: Lists, checklists, and interactive tables ---
    final numBlocks = <Map<String, dynamic>>[
      {
        'id': 'n1',
        'type': 'text',
        'text': 'One',
        'list': 'number',
        'indent': 0,
      },
      {
        'id': 'n2',
        'type': 'text',
        'text': 'Sub A',
        'list': 'number',
        'indent': 1,
      },
      {
        'id': 'n3',
        'type': 'text',
        'text': 'Sub B',
        'list': 'number',
        'indent': 1,
      },
      {
        'id': 'n4',
        'type': 'text',
        'text': 'Two',
        'list': 'number',
        'indent': 0,
      },
      {'id': 'brk', 'type': 'text', 'text': 'Break'},
      {
        'id': 'n5',
        'type': 'text',
        'text': 'Fresh 1',
        'list': 'number',
        'indent': 0,
      },
    ];
    check(
      ListUtils.numberFor(numBlocks, 0) == 1 &&
          ListUtils.numberFor(numBlocks, 1) == 1 &&
          ListUtils.numberFor(numBlocks, 2) == 2 &&
          ListUtils.numberFor(numBlocks, 3) == 2 &&
          ListUtils.numberFor(numBlocks, 5) == 1 &&
          ListUtils.bulletGlyph(0) == '•' &&
          ListUtils.bulletGlyph(1) == '◦' &&
          ListUtils.bulletGlyph(2) == '▪',
      'Multi-level list numbering and bullet glyphs compute independently per level',
    );
    final movedIdx = ListUtils.moveBlock(numBlocks, 2, -1);
    check(
      movedIdx == 1 && numBlocks[1]['id'] == 'n3',
      'ListUtils.moveBlock reorders items cleanly within bounds',
    );
    final chkBlocks = <Map<String, dynamic>>[
      {
        'id': 'c1',
        'type': 'check',
        'text': 'Task A',
        'done': true,
        'indent': 0,
      },
      {
        'id': 'c2',
        'type': 'check',
        'text': 'Sub A1',
        'done': false,
        'indent': 1,
      },
      {
        'id': 'c3',
        'type': 'check',
        'text': 'Task B',
        'done': false,
        'indent': 0,
      },
    ];
    final sortedChanged = ChecklistUtils.sortContiguousRun(chkBlocks, 0);
    check(
      sortedChanged &&
          chkBlocks[0]['id'] == 'c3' &&
          chkBlocks[1]['id'] == 'c1' &&
          chkBlocks[2]['id'] == 'c2',
      'Checklist auto-sort moves completed parent with nested subtasks to bottom',
    );
    chkBlocks[1]['done'] = false;
    ChecklistUtils.sortContiguousRun(chkBlocks, 1);
    ChecklistUtils.setAll(chkBlocks, true);
    final allCheckedOk = chkBlocks.every((b) => b['done'] == true);
    ChecklistUtils.setAll(chkBlocks, false);
    check(
      allCheckedOk && chkBlocks.every((b) => b['done'] == false),
      'Checklist setAll checks and unchecks every task in the note',
    );
    final pureTbl = <String, dynamic>{
      'id': 'pt',
      'type': 'table',
      'cells': [
        ['H1', 'H2'],
        ['A1', 'A2'],
      ],
    };
    TableUtils.applyStyleToSelection(
      pureTbl,
      const [(0, 0), (0, 1)],
      toggleBold: true,
      align: 'center',
    );
    TableUtils.insertRow(pureTbl, 1);
    TableUtils.insertColumn(pureTbl, 1);
    TableUtils.moveRow(pureTbl, 0, 2);
    TableUtils.moveColumn(pureTbl, 2, 0);
    final movedStyle = TableUtils.cellStyle(pureTbl, 2, 0);
    final parsedTsv = TableUtils.parseTsv('X\tY\tZ\r\n1\t2\t3\r\n');
    TableUtils.pasteTsv(
      pureTbl,
      'P1\tP2\tP3\tP4\nQ1\tQ2\tQ3\tQ4',
      startRow: 1,
      startCol: 0,
    );
    final exportedTsv = TableUtils.exportTsv(
      TableUtils.cellsOf(pureTbl),
      r1: 1,
      r2: 2,
      c1: 0,
      c2: 1,
    );
    final exportedHtml = TableUtils.exportHtml(TableUtils.cellsOf(pureTbl));
    final fromPipe = TableUtils.textToCells(
      'Name | Role\nAlice | Lead\nBob | QA',
    );
    final backToText = TableUtils.cellsToText(fromPipe);
    check(
      movedStyle['bold'] == true &&
          movedStyle['align'] == 'center' &&
          parsedTsv.length == 2 &&
          parsedTsv.first.length == 3 &&
          (pureTbl['cells'] as List).length == 3 &&
          (pureTbl['cells'][0] as List).length == 4 &&
          exportedTsv == 'P1\tP2\nQ1\tQ2' &&
          exportedHtml.contains('<table>') &&
          fromPipe.length == 3 &&
          fromPipe[1][0] == 'Alice' &&
          backToText.contains('Alice\tLead'),
      'TableUtils row/column operations, style tracking, Excel TSV paste/export, and text conversion work',
    );
    // Real Windows UI checks for Stage 4 on a clean showcase note
    final stage4Note = lib.create();
    stage4Note.title = 'Stage 4 Lists & Tables';
    stage4Note.blocks = [
      {
        'id': uid(),
        'type': 'text',
        'text': 'Project Checklist & Schedule',
        'marks': [
          {'a': 0, 'b': 28, 's': 'heading'},
        ],
      },
      {
        'id': uid(),
        'type': 'text',
        'text': 'Outline scope\nReview milestones\nPrepare release',
        'marks': <dynamic>[],
      },
      {
        'id': uid(),
        'type': 'text',
        'text': 'Buy adapters\nVerify cable\nPack laptop',
        'marks': <dynamic>[],
      },
      {
        'id': uid(),
        'type': 'text',
        'text': 'Item | Qty | Price\nNotebook | 2 | 450\nPen | 5 | 120',
        'marks': <dynamic>[],
      },
    ];
    lib.changed(stage4Note);
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 200));
    await uiController.tap(find.text(stage4Note.title).first);
    await uiController.pump(const Duration(milliseconds: 420));
    final s4Editor = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    check(
      s4Editor.note.id == stage4Note.id,
      'Selecting Stage 4 showcase note opens it in the editor',
    );
    // 1) Multi-line text -> dash list, nested level, type switch, reorder, soft break
    final listSrc = stage4Note.blocks[1];
    s4Editor.active = s4Editor.controller(listSrc);
    s4Editor.activeId = listSrc['id'] as String;
    s4Editor.listStyle('dash');
    await uiController.pump(const Duration(milliseconds: 150));
    final dashItems = stage4Note.blocks
        .where((b) => b['list'] == 'dash')
        .toList();
    check(
      dashItems.length == 3 && dashItems[1]['text'] == 'Review milestones',
      'Multi-line text converts into dash list items',
    );
    s4Editor.active = s4Editor.controller(dashItems[1]);
    s4Editor.activeId = dashItems[1]['id'] as String;
    s4Editor.indent(1);
    s4Editor.moveActiveBlock(1);
    await uiController.pump(const Duration(milliseconds: 120));
    final idxMoved = stage4Note.blocks.indexWhere(
      (b) => b['id'] == dashItems[1]['id'],
    );
    check(
      dashItems[1]['indent'] == 1 && idxMoved == 3,
      'List item indents and moves down cleanly',
    );
    s4Editor.moveActiveBlock(-1);
    s4Editor.listStyle('number');
    s4Editor.insertSoftBreak(dashItems[1]);
    s4Editor.continueList(dashItems[1], dashItems[1]['text'] as String);
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      dashItems[1]['list'] == 'number' &&
          (dashItems[1]['text'] as String).contains('\n'),
      'List type switching and Shift+Enter soft line break work inside a list item',
    );
    // 2) Multi-line text -> checklist, nested task, persisted auto-sort, check/uncheck all
    final chkSrc = stage4Note.blocks.firstWhere(
      (b) => (b['text'] as String? ?? '').startsWith('Buy adapters'),
    );
    s4Editor.active = s4Editor.controller(chkSrc);
    s4Editor.activeId = chkSrc['id'] as String;
    s4Editor.active!.selection = TextSelection(
      baseOffset: 0, extentOffset: s4Editor.active!.text.length,
    );
    s4Editor.convertTextToChecklist();
    await uiController.pump(const Duration(milliseconds: 150));
    final s4Checks = stage4Note.blocks
        .where((b) => b['type'] == 'check')
        .toList();
    check(
      s4Checks.length == 3,
      'Multi-line text converts into an interactive checklist',
    );
    s4Editor.active = s4Editor.controller(s4Checks[1]);
    s4Editor.activeId = s4Checks[1]['id'] as String;
    s4Editor.indent(1);
    await lib.preference('autoSortChecklists', 'true');
    await lib.flush();
    final sortPrefRead = Library();
    await sortPrefRead.open(directory: path);
    check(
      sortPrefRead.autoSortChecklists == true,
      'Auto-sort checklists preference persists in SQLite settings',
    );
    sortPrefRead.dispose();
    s4Editor.toggleCheckItem(s4Checks[0], true);
    await uiController.pump(const Duration(milliseconds: 150));
    final checksAfterSort = stage4Note.blocks
        .where((b) => b['type'] == 'check')
        .toList();
    check(
      checksAfterSort.first['text'] == 'Pack laptop' &&
          checksAfterSort[1]['text'] == 'Buy adapters' &&
          checksAfterSort[2]['text'] == 'Verify cable',
      'Checking a task moves it and its nested subtask to the bottom when auto-sort is enabled',
    );
    s4Editor.toggleCheckItem(s4Checks[0], false);
    await uiController.pump(const Duration(milliseconds: 120));
    final checksAfterUncheck = stage4Note.blocks
        .where((b) => b['type'] == 'check')
        .toList();
    check(
      checksAfterUncheck.first['text'] == 'Pack laptop' &&
          checksAfterUncheck.every((b) => b['done'] != true),
      'Unchecking a task restores active status cleanly',
    );
    s4Editor.setAllChecklists(true);
    final allDone = stage4Note.blocks
        .where((b) => b['type'] == 'check')
        .every((b) => b['done'] == true);
    s4Editor.setAllChecklists(false);
    // Keep one task checked for the visual screenshot
    s4Editor.toggleCheckItem(s4Checks[2], true);
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      allDone &&
          stage4Note.blocks
                  .where((b) => b['type'] == 'check' && b['done'] == true)
                  .length ==
              1,
      'Check all and uncheck all toggle every checklist item in the editor',
    );
    // 3) Text -> Table, selection handles, formatting, Tab auto-row, Excel TSV paste, Table -> Text
    final tblSrc = stage4Note.blocks.firstWhere(
      (b) => (b['text'] as String? ?? '').startsWith('Item | Qty'),
    );
    s4Editor.active = s4Editor.controller(tblSrc);
    s4Editor.activeId = tblSrc['id'] as String;
    s4Editor.convertTextToTable();
    await uiController.pump(const Duration(milliseconds: 200));
    final s4TblBlock = stage4Note.blocks.firstWhere(
      (b) => b['type'] == 'table',
    );
    final s4TblState = uiController.state<TableBlockWidgetState>(
      find.byType(TableBlockWidget).first,
    );
    check(
      (s4TblBlock['cells'] as List).length == 3 &&
          (s4TblBlock['cells'][0] as List).length == 3 &&
          s4TblBlock['cells'][1][0] == 'Notebook',
      'Delimited text converts into a structured table block',
    );
    final s4FirstCell = find.byKey(ValueKey('${s4TblBlock['id']}-0-0'));
    await uiController.ensureVisible(s4FirstCell);
    await uiController.tap(s4FirstCell);
    await uiController.pump(const Duration(milliseconds: 120));
    await tableMenu(s4TblBlock, 'select_row');
    await tableMenu(s4TblBlock, 'bold');
    check(
      s4TblState.selectedCoords().length == 3 &&
          TableUtils.cellStyle(s4TblBlock, 0, 0)['bold'] == true &&
          TableUtils.cellStyle(s4TblBlock, 0, 2)['bold'] == true,
      'Table menu selects the entire row and formats all selected cells',
    );
    await tableMenu(s4TblBlock, 'select_all');
    check(
      s4TblState.selectedCoords().length == 9,
      'Table menu selects the entire table',
    );
    // Tab from the very last cell appends a new row automatically
    s4TblState.tabStep(fromRow: 2, fromCol: 2);
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      (s4TblBlock['cells'] as List).length == 4 &&
          s4TblState.anchorRow == 3 &&
          s4TblState.anchorCol == 0,
      'Tab from the last table cell automatically appends and focuses a new row',
    );
    // Paste Excel TSV into the new row (auto-expands columns if needed)
    await Native.writeClipboardRich('Marker\t3\t210');
    await s4TblState.pasteFromExcel();
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      s4TblBlock['cells'][3][0] == 'Marker' &&
          s4TblBlock['cells'][3][2] == '210',
      'Excel TSV clipboard data pastes across table cells',
    );
    final selectCol = find.byKey(ValueKey('${s4TblBlock['id']}-3-1'));
    await uiController.ensureVisible(selectCol);
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(selectCol);
    await uiController.pump(const Duration(milliseconds: 100));
    await tableMenu(s4TblBlock, 'select_col');
    await screenshot('$path/../stage4-lists-tables.png');
    s4Editor.convertTableToText(s4TblBlock);
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      stage4Note.blocks.every((b) => b['type'] != 'table') &&
          stage4Note.blocks.any(
            (b) => (b['text'] as String? ?? '').contains('Notebook\t2\t450'),
          ),
      'Table converts cleanly back into tab-separated text',
    );
    await lib.preference('autoSortChecklists', 'false');
    await uiController.tap(find.text(n.title).first);
    await uiController.pump(const Duration(milliseconds: 420));
    await lib.purge(stage4Note);
    await uiController.pump(const Duration(milliseconds: 200));
    // --- Stage 5: Tags (autocomplete, AND/OR, rename, merge, bulk delete, plain text), Smart Folders & Gallery ---
    final hyphenTags = TagUtils.extract(
      'Notes for #work-2026 and #my_project #проект-1',
    );
    final suggestedTags = TagUtils.suggestions(
      ['#work-2026', '#workshop', '#my_project', '#ideas'],
      'wo',
      exclude: const {'#workshop'},
    );
    check(
      hyphenTags.containsAll(['#work-2026', '#my_project', '#проект-1']) &&
          suggestedTags.length == 1 &&
          suggestedTags.first == '#work-2026',
      'TagUtils parses hyphens/underscores/Cyrillic and computes autocomplete suggestions',
    );
    const richTagParagraph = 'Body mentions #alpha-tag inline';
    final tNote1 = lib.create()
      ..title = 'Alpha Beta Note'
      ..tags = '#alpha-tag #beta_1'
      ..blocks = [
        {
          'id': uid(),
          'type': 'text',
          'text': richTagParagraph,
          'marks': <dynamic>[],
        },
        {
          'id': uid(),
          'type': 'check',
          'text': 'Pending item',
          'done': false,
          'marks': <dynamic>[],
        },
      ];
    final tNote2 = lib.create()
      ..title = 'Beta Gamma Note'
      ..tags = '#beta_1 #gamma-2'
      ..blocks = [
        {
          'id': uid(),
          'type': 'text',
          'text': 'Planning #gamma-2 details',
          'marks': <dynamic>[],
        },
      ];
    final tNote3 = lib.create(SystemFolders.quickNotes, 'quick')
      ..title = 'Quick PDF Sketch'
      ..tags = '#gamma-2'
      ..blocks = [
        {
          'id': uid(),
          'type': 'file',
          'name': 'report.pdf',
          'data': base64Encode(utf8.encode('%PDF-1.4\n%%EOF')),
        },
        {
          'id': uid(),
          'type': 'check',
          'text': 'Done task',
          'done': true,
          'marks': <dynamic>[],
        },
      ];
    final inlineStart = richTagParagraph.indexOf('inline');
    tNote1.blocks.first['marks'] = [
      {
        'a': inlineStart,
        'b': inlineStart + 'inline'.length,
        's': LinkUtils.encodeNoteLink(tNote2.id),
      },
      {'a': inlineStart, 'b': inlineStart + 'inline'.length, 's': 'bold'},
    ];
    lib.changed(tNote1);
    lib.changed(tNote2);
    lib.changed(tNote3);
    await lib.flush();
    final andRes = lib.visible(
      'tags',
      '',
      selectedTags: {'#alpha-tag', '#beta_1'},
      tagMatch: 'all',
    );
    final orRes = lib.visible(
      'tags',
      '',
      selectedTags: {'#alpha-tag', '#gamma-2'},
      tagMatch: 'any',
    );
    check(
      andRes.length == 1 && andRes.single.id == tNote1.id && orRes.length == 3,
      'Multi-tag filtering supports both AND (all selected) and OR (any selected) modes',
    );
    // SmartFolderRule: AND/OR, negation, attachment type, checklist states, relative/range dates
    final complexAndRule = SmartFolderRule(
      match: SmartMatchMode.all,
      conditions: [
        const SmartCondition(type: SmartConditionType.tag, value: '#alpha-tag'),
        const SmartCondition(type: SmartConditionType.hasChecklist),
        const SmartCondition(type: SmartConditionType.checklistIncomplete),
        const SmartCondition(
          type: SmartConditionType.updated,
          date: SmartDateFilter(mode: 'today'),
        ),
        const SmartCondition(type: SmartConditionType.pinned, negate: true),
      ],
    );
    final complexOrRule = SmartFolderRule(
      match: SmartMatchMode.any,
      conditions: [
        const SmartCondition(
          type: SmartConditionType.attachmentType,
          value: 'pdf',
        ),
        const SmartCondition(type: SmartConditionType.quickNote),
      ],
    );
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final rangeRule = SmartFolderRule(
      match: SmartMatchMode.all,
      conditions: [
        SmartCondition(
          type: SmartConditionType.created,
          date: SmartDateFilter(
            mode: 'range',
            fromMs: nowMs - const Duration(hours: 1).inMilliseconds,
            toMs: nowMs + const Duration(hours: 1).inMilliseconds,
          ),
        ),
        const SmartCondition(type: SmartConditionType.checklistCompleted),
      ],
    );
    check(
      complexAndRule.matches(tNote1) &&
          !complexAndRule.matches(tNote2) &&
          complexOrRule.matches(tNote3) &&
          !complexOrRule.matches(tNote2) &&
          rangeRule.matches(tNote3) &&
          !rangeRule.matches(tNote1),
      'SmartFolderRule evaluates AND/OR, negation, attachment types, checklist states, and date ranges',
    );
    // Smart folder persistence, edit, and tag rename sync
    final advSmart = await lib.createSmartFolder(
      'Active Alpha',
      complexAndRule,
    );
    await lib.flush();
    final sfRead = Library();
    await sfRead.open(directory: path);
    final sfReloaded = sfRead.folders.firstWhere((f) => f.id == advSmart.id);
    check(
      sfRead.visible(sfReloaded.id, '').any((x) => x.id == tNote1.id),
      'Advanced JSON smart folder rule persists across reopening SQLite',
    );
    sfRead.dispose();
    await lib.renameTag('#alpha-tag', '#alpha-v2');
    check(
      tNote1.tagSet.contains('#alpha-v2') &&
          !lib.tags().contains('#alpha-tag') &&
          (tNote1.blocks.first['text'] as String).contains('#alpha-v2') &&
          lib.visible(advSmart.id, '').any((x) => x.id == tNote1.id),
      'Renaming a tag updates note tags, inline text, smart folder rules, and hides the old tag',
    );
    final tagReload = Library();
    try {
      await tagReload.open(directory: path);
      final reloadedTagNote = tagReload.notes.firstWhere(
        (note) => note.id == tNote1.id,
      );
      final block = reloadedTagNote.blocks.first;
      final actual = block['text'] as String;
      final link = LinkUtils.extractBlockLinks(block).firstOrNull;
      final bold = (block['marks'] as List).firstWhere((m) => m['s'] == 'bold');
      check(
        actual == 'Body mentions #alpha-v2 inline' &&
            link?.displayText == 'inline' &&
            link?.noteId == tNote2.id &&
            actual.substring(bold['a'] as int, bold['b'] as int) == 'inline',
        'Global tag rename preserves link targets and formatting after reopening SQLite',
      );
    } finally {
      tagReload.dispose();
    }
    await lib.mergeTags('#alpha-v2', '#beta_1');
    check(
      !lib.tags().contains('#alpha-v2') &&
          tNote1.tagSet.contains('#beta_1') &&
          tNote1.tags.split(' ').where((t) => t == '#beta_1').length == 1,
      'Merging tags deduplicates and removes the merged source tag',
    );
    await lib.convertTagToPlainText('#gamma-2', onlyNote: tNote2);
    check(
      !tNote2.tagSet.contains('#gamma-2') &&
          (tNote2.blocks.first['text'] as String).contains(
            'Planning gamma-2 details',
          ),
      'Converting a tag to plain text strips # while keeping the word in text',
    );
    await lib.deleteTags(['#beta_1', '#gamma-2']);
    check(
      !lib.tags().contains('#beta_1') &&
          !lib.tags().contains('#gamma-2') &&
          tNote1.tagSet.isEmpty,
      'Bulk tag deletion removes selected tags from all notes and auto-hides unused tags',
    );
    await lib.updateSmartFolder(
      advSmart,
      name: 'Quick & PDFs',
      rule: complexOrRule,
    );
    check(
      advSmart.name == 'Quick & PDFs' &&
          lib.visible(advSmart.id, '').any((x) => x.id == tNote3.id),
      'Smart folder criteria and name can be edited dynamically',
    );
    await lib.removeFolder(advSmart);
    check(
      !lib.notes.firstWhere((x) => x.id == tNote3.id).purged &&
          lib.notes.firstWhere((x) => x.id == tNote3.id).deleted == null,
      'Deleting an advanced smart folder preserves all original notes',
    );
    // Convert regular folder into smart folder without losing notes
    final regFolder = Folder(id: uid(), name: 'Sprint Plan');
    lib.folders.add(regFolder);
    await lib.folderSave(regFolder);
    tNote2.folder = regFolder.id;
    lib.changed(tNote2);
    await lib.flush();
    await lib.convertFolderToSmart(regFolder);
    check(
      regFolder.rule != null &&
          tNote2.folder == SystemFolders.notes &&
          tNote2.tagSet.contains('#sprint_plan') &&
          lib.visible(regFolder.id, '').any((x) => x.id == tNote2.id),
      'Converting a regular folder into a smart folder tags notes, moves them safely, and matches them',
    );
    await lib.removeFolder(regFolder);
    await lib.deleteTag('#sprint_plan');
    // Verify Smart Folders pick up already-existing notes across bare tags, subfolders, links, and custom conversion rules
    final retroParent = Folder(id: uid(), name: 'Retro Parent');
    final retroChild = Folder(
      id: uid(),
      name: 'Retro Sub',
      parent: retroParent.id,
    );
    lib.folders.addAll([retroParent, retroChild]);
    await lib.folderSave(retroParent);
    await lib.folderSave(retroChild);
    final retroNote = lib.create(retroChild.id)
      ..title = 'Existing Legacy Note'
      ..tags =
          'legacy_tag' // bare tag without `#`
      ..blocks = [
        {'id': uid(), 'type': 'text', 'text': 'Old note', 'marks': <dynamic>[]},
        {
          'id': uid(),
          'type': 'link',
          'display': 'compact',
          'url': 'https://example.org',
          'host': 'example.org',
          'title': 'Example',
        },
      ];
    lib.changed(retroNote);
    await lib.flush();
    final retroSmart = await lib.createSmartFolder(
      'Retro Smart',
      SmartFolderRule(
        match: SmartMatchMode.all,
        conditions: [
          const SmartCondition(
            type: SmartConditionType.tag,
            value: '#legacy_tag',
          ),
          SmartCondition(
            type: SmartConditionType.folder,
            value: retroParent.id,
          ),
          const SmartCondition(type: SmartConditionType.hasAttachments),
        ],
      ),
    );
    check(
      lib.visible(retroSmart.id, '').any((x) => x.id == retroNote.id),
      'New Smart Folders pick up already-existing notes (including bare tags, nested subfolders, and link attachments)',
    );
    final customConvFolder = Folder(id: uid(), name: 'Custom Convert');
    lib.folders.add(customConvFolder);
    await lib.folderSave(customConvFolder);
    retroNote.folder = customConvFolder.id;
    lib.changed(retroNote);
    await lib.convertFolderToSmart(
      customConvFolder,
      customRule: const SmartFolderRule(
        match: SmartMatchMode.all,
        conditions: [
          SmartCondition(type: SmartConditionType.tag, value: '#custom_retro'),
        ],
      ),
    );
    check(
      retroNote.tagSet.contains('#custom_retro') &&
          lib.visible(customConvFolder.id, '').any((x) => x.id == retroNote.id),
      'Converting a regular folder with a custom Smart Folder rule retains and matches existing notes',
    );
    await lib.removeFolder(customConvFolder);
    await lib.removeFolder(retroSmart);
    await lib.removeFolder(retroChild);
    await lib.removeFolder(retroParent);
    await lib.purge(retroNote);
    await uiController.pump(const Duration(milliseconds: 200));
    // UI checks: inline #tag autocomplete, sidebar multi-tag AND/OR, Smart Folder Dialog, Gallery View
    final s5Editor = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    final acBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Check #id',
      'marks': <dynamic>[],
    };
    n.blocks.add(acBlk);
    s5Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    final acCtrl = s5Editor.controller(acBlk);
    s5Editor.active = acCtrl;
    s5Editor.activeId = acBlk['id'] as String;
    const completionSource = 'Calendrical\nCalend';
    lib.customDictionary.add('Calendarium');
    acCtrl.value = TextEditingValue(
      text: completionSource,
      selection: TextSelection.collapsed(offset: completionSource.length),
    );
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      find.widgetWithText(ActionChip, 'Calendrical').evaluate().isEmpty &&
          find.widgetWithText(ActionChip, 'Calendarium').evaluate().isEmpty &&
          acCtrl.text == completionSource,
      'Ordinary typing does not show note or dictionary word predictions',
    );
    lib.customDictionary.remove('Calendarium');
    acCtrl.value = const TextEditingValue(
      text: 'Check #id',
      selection: TextSelection.collapsed(offset: 9),
    );
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      find
          .byKey(const ValueKey('inline-tag-suggest-#ideas'))
          .evaluate()
          .isNotEmpty,
      'Typing # prefix in editor shows inline tag autocomplete suggestions',
    );
    await uiController.tap(
      find.byKey(const ValueKey('inline-tag-suggest-#ideas')),
    );
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      acCtrl.text == 'Check ' && n.tags.split(' ').contains('#ideas'),
      'Tapping an inline tag suggestion adds metadata and removes the token',
    );
    n.blocks.remove(acBlk);
    s5Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    // Auto-list shortcuts: "1. " -> numbered list, "- " -> checklist (single-line and multi-line)
    final numAutoBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': '1. ',
      'marks': <dynamic>[],
    };
    n.blocks.add(numAutoBlk);
    s5Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    final numAutoCtrl = s5Editor.controller(numAutoBlk);
    numAutoCtrl.value = const TextEditingValue(
      text: '1. ',
      selection: TextSelection.collapsed(offset: 3),
    );
    final numTriggered = s5Editor.handleAutoListShortcut(
      numAutoBlk,
      numAutoCtrl,
    );
    await uiController.pump(const Duration(milliseconds: 100));
    check(
      numTriggered &&
          numAutoBlk['list'] == 'number' &&
          numAutoBlk['text'] == '',
      'Typing "1. " automatically activates a numbered list',
    );
    final chkAutoBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Intro\n- [ ] ',
      'marks': <dynamic>[],
    };
    n.blocks.add(chkAutoBlk);
    s5Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    final chkAutoCtrl = s5Editor.controller(chkAutoBlk);
    chkAutoCtrl.value = const TextEditingValue(
      text: 'Intro\n- [ ] ',
      selection: TextSelection.collapsed(offset: 12),
    );
    final chkTriggered = s5Editor.handleAutoListShortcut(
      chkAutoBlk,
      chkAutoCtrl,
    );
    await uiController.pump(const Duration(milliseconds: 120));
    final spawnedCheck = n.blocks.last;
    check(
      chkTriggered &&
          chkAutoBlk['text'] == 'Intro' &&
          spawnedCheck['type'] == 'check' &&
          spawnedCheck['done'] == false &&
          spawnedCheck['text'] == '',
      'Typing "- [ ] "  on a new line automatically activates an interactive checklist',
    );
    n.blocks.remove(spawnedCheck);
    n.blocks.remove(chkAutoBlk);
    n.blocks.remove(numAutoBlk);
    s5Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    // Sidebar multi-tag AND/OR filter UI
    await uiController.ensureVisible(
      find.byKey(const ValueKey('sidebar-tag-#ideas')),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.byKey(const ValueKey('sidebar-tag-#ideas')));
    await uiController.pump(const Duration(milliseconds: 150));
    await uiController.ensureVisible(
      find.byKey(const ValueKey('sidebar-tag-#личное')),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.byKey(const ValueKey('sidebar-tag-#личное')));
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      find.byKey(const ValueKey('tag-match-all')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('tag-match-any')).evaluate().isNotEmpty,
      'Selecting multiple sidebar tags exposes AND/OR filter toggle',
    );
    await uiController.ensureVisible(
      find.byKey(const ValueKey('tag-match-any')),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.byKey(const ValueKey('tag-match-any')));
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      lib.tagMatchMode == 'any',
      'Tag match toggle switches between AND and OR filter modes',
    );
    await uiController.ensureVisible(
      find.byKey(const ValueKey('tag-match-all')),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.byKey(const ValueKey('tag-match-all')));
    await uiController.ensureVisible(
      find.byKey(const ValueKey('tag-filter-clear')),
    );
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.byKey(const ValueKey('tag-filter-clear')));
    await uiController.pump(const Duration(milliseconds: 150));
    // Smart Folder Rule Builder Dialog visual & functional check
    final sfDialogFuture = showSmartFolderDialog(
      context: uiController.element(find.byType(app.Home)),
      lib: lib,
      initialName: 'Work Priority',
      initialRule: SmartFolderRule(
        match: SmartMatchMode.all,
        conditions: [
          const SmartCondition(type: SmartConditionType.tag, value: '#ideas'),
          const SmartCondition(type: SmartConditionType.hasChecklist),
        ],
      ),
    );
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      find.byKey(const ValueKey('smart-folder-dialog')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('sf-add-condition')).evaluate().isNotEmpty,
      'Smart Folder builder dialog renders AND/OR criteria editor',
    );
    await screenshot('$path/../stage5-smart-folder.png');
    await uiController.tap(find.text('Cancel').last);
    await sfDialogFuture;
    await uiController.pump(const Duration(milliseconds: 150));
    // Stage 6.1 checks: Gallery removed, redundant 'Notes' folder tab removed, 'Title' format style removed
    check(
      find.byKey(const ValueKey('view-mode-gallery')).evaluate().isEmpty &&
          find.byKey(const ValueKey('view-mode-list')).evaluate().isEmpty &&
          find.byKey(const ValueKey('folder-drop-notes')).evaluate().isEmpty,
      'Gallery switcher and redundant Notes folder tab are removed from the workspace chrome',
    );
    await lib.purge(tNote1);
    await lib.purge(tNote2);
    await lib.purge(tNote3);
    await uiController.pump(const Duration(milliseconds: 200));
    await uiController.tap(find.text(n.title).first);
    await uiController.pump(const Duration(milliseconds: 420));
    final s61Editor = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    await tapEditorTool('focus-format');
    bool hasStyle(String id) =>
        find.byKey(ValueKey('focus-style-$id')).evaluate().isNotEmpty;
    check(
      !hasStyle('title') && hasStyle('heading') && hasStyle('subheading'),
      'The Aa menu offers headings and subheadings, not the removed Title style',
    );
    await uiController.tapAt(const Offset(5, 65));
    await uiController.pump(const Duration(milliseconds: 260));

    // --- Stage 6.3 checks: Markdown importer, 5-format exporter (incl. Cyrillic PDF),
    // folder double-click rename, per-folder grouping, two-step swipe tiles,
    // Attachments catalog, empty-line Backspace/Delete, startup last note, WebDAV test ---
    final mdSample = '''---
title: Импорт Markdown
tags: [работа, #план]
---

## Раздел задач
---
- [ ] Первая задача
- [x] Готовая задача
* Маркированный пункт
1. Нумерованный пункт
> Важная цитата

| Колонка A | Колонка B |
| --- | --- |
| Значение 1 | Значение 2 |

Текст с **жирным**, *курсивом*, ~~зачёркнутым~~, `кодом` и [ссылкой](https://example.com).
''';
    final mdParsed = MarkdownImporter.parse(
      mdSample,
      fallbackTitle: 'fallback',
    );
    check(
      mdParsed.title == 'Импорт Markdown' &&
          mdParsed.tags.contains('#работа') &&
          mdParsed.blocks.any((b) => b['type'] == 'divider') &&
          mdParsed.blocks.any(
            (b) => b['type'] == 'check' && b['done'] == true,
          ) &&
          mdParsed.blocks.any((b) => b['type'] == 'table') &&
          mdParsed.blocks.any((b) => b['quote'] == true) &&
          mdParsed.blocks.any((b) => b['list'] == 'bullet') &&
          mdParsed.blocks.any((b) => b['list'] == 'number') &&
          mdParsed.blocks.any(
            (b) => (b['marks'] as List? ?? []).any(
              (m) => m['s'] == 'url:https://example.com',
            ),
          ),
      'MarkdownImporter converts --- dividers, headings, checklists, lists, quotes, tables, inline styles, and frontmatter',
    );

    final exportNote = Note(
      id: 'exp-test',
      title: 'Экспорт Заметки',
      tags: '#тест',
      blocks: mdParsed.blocks,
    );
    final expMd = NoteExporter.toMarkdown(exportNote);
    final expTxt = NoteExporter.toPlainText(exportNote);
    final expHtml = NoteExporter.toHtml(exportNote);
    final expPdf = await NoteExporter.toPdfBytes(exportNote);
    final pdfHeader = ascii.decode(expPdf.take(8).toList(), allowInvalid: true);
    final pdfTail = ascii.decode(
      expPdf.skip(expPdf.length - 12).toList(),
      allowInvalid: true,
    );
    check(
      expMd.contains('---') &&
          expMd.contains('- [x] Готовая задача') &&
          expTxt.contains('Экспорт Заметки') &&
          expHtml.contains('<!DOCTYPE html>') &&
          expHtml.contains('<table>') &&
          expHtml.contains('Экспорт Заметки') &&
          RegExp(r'^%PDF-1\.[4-7]').hasMatch(pdfHeader) &&
          pdfTail.contains('%%EOF') &&
          expPdf.length > 1000,
      'NoteExporter generates Markdown, Plain Text, standalone HTML, and a valid multi-element Cyrillic PDF',
    );
    final exportPdfObjects = latin1.decode(expPdf);
    check(
      exportPdfObjects.contains('/ToUnicode') &&
          RegExp(r'/Subtype\s*/Link').hasMatch(exportPdfObjects) &&
          exportPdfObjects.contains('/URI') &&
          exportPdfObjects.contains('https://example.com'),
      'Exported PDF includes Unicode text mapping and a real link annotation',
    );
    final exportRender =
        await Native.call('renderPdfPage', {
              'data': base64Encode(expPdf),
              'index': 0,
              'maxEdge': 160,
            })
            as Map<String, dynamic>;
    check(
      (exportRender['pageCount'] as int) >= 1 &&
          base64Decode(exportRender['data'] as String).take(4).join(',') ==
              '137,80,78,71',
      'Windows PDF renderer opens the actual exported note and returns a PNG',
    );

    // Empty line Backspace / Delete removal check
    final emptyBlock = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': '',
      'marks': <dynamic>[],
    };
    final prevCount = n.blocks.length;
    n.blocks.add(emptyBlock);
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 160));
    final deletedEmpty = s61Editor.handleEmptyOrBoundaryDelete(
      emptyBlock,
      backward: true,
    );
    await uiController.pump(const Duration(milliseconds: 160));
    check(
      deletedEmpty && n.blocks.length == prevCount,
      'Pressing Backspace on an empty text block deletes the empty line cleanly',
    );

    // Per-folder grouping (date / tags / none) + Double-click folder heading rename
    final grpFolder = Folder(id: uid(), name: 'Stage63 Folder');
    lib.folders.add(grpFolder);
    await lib.folderSave(grpFolder);
    final gNote1 = lib.create(grpFolder.id)
      ..title = 'Tagged Note'
      ..tags = '#work';
    final gNote2 = lib.create(grpFolder.id)..title = 'Plain Note';
    lib.changed(gNote1);
    lib.changed(gNote2);
    await lib.setGroupForView(grpFolder.id, 'tags');
    await uiController.pump(const Duration(milliseconds: 160));
    await uiController.ensureVisible(find.text('Stage63 Folder').first);
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.text('Stage63 Folder').first);
    await uiController.pump(const Duration(milliseconds: 220));
    check(
      lib.effectiveGroup(grpFolder.id) == 'tags' &&
          find.text('#work').evaluate().isNotEmpty &&
          find.text('Untagged').evaluate().isNotEmpty,
      'Folder grouping by tags displays tag sections and Untagged group',
    );
    await lib.setGroupForView(grpFolder.id, 'none');
    await uiController.pump(const Duration(milliseconds: 180));
    check(
      lib.effectiveGroup(grpFolder.id) == 'none' &&
          find.text('Untagged').evaluate().isEmpty,
      'No grouping mode renders a flat note list without section headers',
    );

    // New combined grouping and sort orders persist together. Legacy modes
    // are still readable, including flat lists from older releases.
    await lib.setGroupingForView(grpFolder.id,(criterion:NoteGroupingCriterion.title,ascending:false));
    await lib.setGroupingForView(SystemFolders.recent,(criterion:NoteGroupingCriterion.created,ascending:true));
    await lib.flush();
    final groupingRead=Library();
    await groupingRead.open(directory:path);
    check(groupingRead.groupingForDialog(grpFolder.id)==(criterion:NoteGroupingCriterion.title,ascending:false) &&
      groupingRead.groupingForDialog(SystemFolders.recent)==(criterion:NoteGroupingCriterion.created,ascending:true),
      'Combined group criteria and direction survive native SQLite reopen for folder and system view');
    groupingRead.dispose();
    await lib.setGroupForView(grpFolder.id,'none');
    await lib.setSortForView(grpFolder.id,resetToDefault:true);
    await lib.setGroupForView(SystemFolders.recent,'date');
    await lib.setSortForView(SystemFolders.recent,resetToDefault:true);
    await uiController.pump(const Duration(milliseconds:160));
    // Double-click folder title to rename inline
    final headingFinder = find.byKey(const ValueKey('folder-heading-title'));
    await uiController.tap(headingFinder);
    await uiController.pump(const Duration(milliseconds: 60));
    await uiController.tap(headingFinder);
    await uiController.pump(const Duration(milliseconds: 180));
    final headingInput = find.byKey(const ValueKey('folder-heading-input'));
    final inlineRenameStarted = headingInput.evaluate().isNotEmpty;
    if (inlineRenameStarted) {
      final tf = uiController.widget<TextField>(headingInput);
      tf.controller!.text = 'Renamed Inline';
      tf.onSubmitted!('Renamed Inline');
      await uiController.pump(const Duration(milliseconds: 220));
    }
    check(
      inlineRenameStarted && grpFolder.name == 'Renamed Inline',
      'Double-clicking the open folder title renames the folder inline',
    );

    // Two-step swipe tile: first swipe left opens Move/Share/Delete tray without deleting;
    // second swipe left deletes the note. First swipe right opens Pin tray; second swipe right pins.
    final swipeFinder = find.byKey(ValueKey('swipe-${gNote2.id}'));
    await uiController.drag(swipeFinder, const Offset(110, 0));
    await uiController.pump(const Duration(milliseconds: 360));
    final pinTrayShown =
        find.byKey(ValueKey('swipe-pin-${gNote2.id}')).evaluate().isNotEmpty &&
        !gNote2.pinned;
    await uiController.drag(swipeFinder, const Offset(110, 0));
    await uiController.pump(const Duration(milliseconds: 360));
    final secondSwipePinned = gNote2.pinned;
    await uiController.drag(swipeFinder, const Offset(-140, 0));
    await uiController.pump(const Duration(milliseconds: 360));
    final actionTrayShown =
        find.byKey(ValueKey('swipe-move-${gNote2.id}')).evaluate().isNotEmpty &&
        find
            .byKey(ValueKey('swipe-share-${gNote2.id}'))
            .evaluate()
            .isNotEmpty &&
        find
            .byKey(ValueKey('swipe-delete-${gNote2.id}'))
            .evaluate()
            .isNotEmpty &&
        gNote2.deleted == null;
    await uiController.drag(swipeFinder, const Offset(-140, 0));
    await uiController.pump(const Duration(milliseconds: 360));
    check(
      pinTrayShown &&
          secondSwipePinned &&
          actionTrayShown &&
          gNote2.deleted != null,
      'Two-step swipe reveals Pin / Move+Share+Delete trays on first swipe and executes on second swipe',
    );

    // Attachments tab renders the dedicated Attachments Catalog with source note badges
    await uiController.ensureVisible(find.text('Attachments').first);
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.text('Attachments').first);
    await uiController.pump(const Duration(milliseconds: 280));
    final catalogItems = lib.attachmentCatalog();
    check(
      find
              .byKey(const ValueKey('attachments-catalog-view'))
              .evaluate()
              .isNotEmpty &&
          catalogItems.isNotEmpty &&
          find
              .byKey(ValueKey('att-source-${catalogItems.first.id}'))
              .evaluate()
              .isNotEmpty,
      'Attachments tab renders concrete attachments with clickable source-note badges',
    );
    await screenshot('$path/../stage63-attachments.png');
    await uiController.tap(
      find.byKey(ValueKey('att-source-${catalogItems.first.id}')),
    );
    await uiController.pump(const Duration(milliseconds: 300));
    check(
      find.byType(NoteEditor).evaluate().isNotEmpty,
      'Clicking an attachment source badge navigates directly to its parent note',
    );

    // Startup last note preference & WebDAV test connection validation
    await lib.preference('openLastNoteOnStartup', 'true');
    final badDav = await lib.testWebDavConnection(
      'http://insecure.local',
      'u',
      'p',
    );
    check(
      lib.openLastNoteOnStartup &&
          lib.resolveLastOpenedNote() != null &&
          !badDav.ok &&
          badDav.statusCode == 0,
      'Open-last-note startup option persists and WebDAV test validates HTTPS URL cleanly',
    );
    // WebDAV URL auto-completion (Nextcloud login URL, dot login, subfolder, concrete file)
    check(
      Library.normalizeWebDavEndpoint(
                'https://cloud.example/remote.php/dav/files/alice/',
                'alice',
              ) ==
              'https://cloud.example/remote.php/dav/files/alice/MANGOnotes/sync.folio' &&
          Library.normalizeWebDavEndpoint(
                'https://cloud.example/remote.php/dav/files/john.doe',
                'john.doe',
              ) ==
              'https://cloud.example/remote.php/dav/files/john.doe/MANGOnotes/sync.folio' &&
          Library.normalizeWebDavEndpoint(
                'https://cloud.example/remote.php/dav/files/',
                'alice',
              ) ==
              'https://cloud.example/remote.php/dav/files/alice/MANGOnotes/sync.folio' &&
          Library.normalizeWebDavEndpoint(
                'https://cloud.example/remote.php/dav/files/alice/Notes/',
                'alice',
              ) ==
              'https://cloud.example/remote.php/dav/files/alice/Notes/sync.folio' &&
          Library.normalizeWebDavEndpoint(
                'https://cloud.example/remote.php/dav/files/alice/custom.folio',
                'alice',
              ) ==
              'https://cloud.example/remote.php/dav/files/alice/custom.folio',
      'WebDAV endpoint normalization auto-appends /MANGOnotes/sync.folio after Nextcloud login',
    );
    // Encrypted WebDAV credentials & startup/edit sync preferences persist silently via DPAPI
    await lib.saveWebDavConfig(
      url:
          'https://cloud.example/remote.php/dav/files/alice/MANGOnotes/sync.folio',
      user: 'alice',
      password: 'app-pass-secret-123',
      syncOnStartup: true,
      syncOnEdit: true,
    );
    // Previous 1.9.5 had no provider selection key. Preserve its native
    // encrypted credential and exact WebDAV settings without rewriting.
    await lib.db.execute("DELETE FROM settings WHERE id='syncProvider'");
    final legacyCipher=await lib.db.getSetting('webDavPassCipher');
    final davReopen = Library();
    await davReopen.open(directory: path);
    check(
      legacyCipher != null && legacyCipher.isNotEmpty &&
          await davReopen.db.getSetting('webDavPassCipher') == legacyCipher &&
          davReopen.syncProvider == 'webdav' &&
          !davReopen.hasGoogleDriveConfig &&
          davReopen.hasWebDavConfig &&
          davReopen.webDavUrl ==
              'https://cloud.example/remote.php/dav/files/alice/MANGOnotes/sync.folio' &&
          davReopen.webDavUser == 'alice' &&
          davReopen.webDavPassword == 'app-pass-secret-123' &&
          davReopen.webDavSyncOnStartup &&
          davReopen.webDavSyncOnEdit,
      'Legacy WebDAV remains active; native DPAPI credential, endpoint and preferences persist without prompting',
    );
    davReopen.dispose();
    await lib.clearWebDavConfig();
    await lib.preference('openLastNoteOnStartup', 'false');
    await lib.purge(gNote1);
    await lib.purge(gNote2);
    await lib.removeFolder(grpFolder);
    await uiController.ensureVisible(find.text('All Notes').first);
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.text('All Notes').first);
    await uiController.pump(const Duration(milliseconds: 220));
    await uiController.tap(find.text(n.title).first);
    await uiController.pump(const Duration(milliseconds: 320));
    // --- Stage 6: External/internal links, >> autocomplete, sections, history, preview cards & Quick Note ---
    final foundUrls = LinkUtils.findUrls(
      'Docs: https://flutter.dev/desktop, mail mailto:hi@folio.app, IDE vscode://file/c:/notes.md.',
    );
    final parsedFolio = LinkUtils.parseFolioUri(
      'folio://quick-note?url=https%3A%2F%2Fexample.com&title=Example&text=Quoted',
    );
    check(
      foundUrls.length == 3 &&
          foundUrls[0].url == 'https://flutter.dev/desktop' &&
          foundUrls[1].url == 'mailto:hi@folio.app' &&
          foundUrls[2].url == 'vscode://file/c:/notes.md' &&
          parsedFolio?.action == 'quick-note' &&
          parsedFolio?.url == 'https://example.com' &&
          LinkUtils.browserBookmarklet().startsWith('javascript:'),
      'LinkUtils detects web/mailto/app URIs, parses folio:// URIs, and builds browser bookmarklet',
    );
    final navHist = NavigationHistory();
    navHist.visit('a');
    navHist.visit('b', sectionBlockId: 's1');
    final bck = navHist.back();
    final fwd = navHist.forward();
    check(
      bck?.noteId == 'a' && fwd?.noteId == 'b' && fwd?.sectionBlockId == 's1',
      'NavigationHistory tracks Back and Forward note/section visits',
    );
    final secBlockId = uid();
    final linkTargetNote = lib.create()
      ..title = 'Architecture Notes'
      ..blocks = [
        {
          'id': secBlockId,
          'type': 'text',
          'text': 'Storage Layer',
          'marks': [
            {'a': 0, 'b': 13, 's': 'heading'},
          ],
        },
        {
          'id': uid(),
          'type': 'text',
          'text': 'SQLite WAL with FTS5 support.',
          'marks': <dynamic>[],
        },
      ];
    final autoLinkText = 'Architecture Notes';
    final secLinkText = 'Architecture Notes › Storage Layer';
    final customLinkText = 'Open storage doc';
    final hostLinkBlkId = uid();
    final hostCardBlkId = uid();
    final linkHostNote = lib.create()
      ..title = 'Stage 6 Links Hub'
      ..blocks = [
        {
          'id': hostLinkBlkId,
          'type': 'text',
          'text':
              'Docs https://flutter.dev/desktop | $autoLinkText | $secLinkText | $customLinkText',
          'marks': [
            {
              'a': 35,
              'b': 35 + autoLinkText.length,
              's': LinkUtils.encodeNoteLink(linkTargetNote.id, autoTitle: true),
            },
            {
              'a': 38 + autoLinkText.length,
              'b': 38 + autoLinkText.length + secLinkText.length,
              's': LinkUtils.encodeNoteLink(
                linkTargetNote.id,
                sectionBlockId: secBlockId,
                autoTitle: true,
              ),
            },
            {
              'a': 41 + autoLinkText.length + secLinkText.length,
              'b':
                  41 +
                  autoLinkText.length +
                  secLinkText.length +
                  customLinkText.length,
              's': LinkUtils.encodeNoteLink(
                linkTargetNote.id,
                autoTitle: false,
              ),
            },
          ],
        },
        {
          'id': hostCardBlkId,
          'type': 'link',
          'url': 'https://flutter.dev/desktop',
          'host': 'flutter.dev',
          'title': 'Flutter for Desktop',
          'description':
              'Build native Windows applications with hardware-accelerated UI.',
        },
      ];
    lib.changed(linkTargetNote);
    lib.changed(linkHostNote);
    // Rename target note and verify auto-title links update while custom text stays intact
    linkTargetNote.title = 'System Architecture';
    lib.changed(linkTargetNote);
    final syncedCount = lib.syncInternalLinks();
    final hostTextAfterSync = linkHostNote.blocks.first['text'] as String;
    check(
      syncedCount == 1 &&
          hostTextAfterSync.contains('System Architecture') &&
          hostTextAfterSync.contains('System Architecture › Storage Layer') &&
          hostTextAfterSync.contains('Open storage doc') &&
          !hostTextAfterSync.contains('Architecture Notes'),
      'Renaming a target note automatically updates auto-titled note/section links while keeping custom text',
    );
    await lib.flush();
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 200));
    await uiController.ensureVisible(find.text('Stage 6 Links Hub').first);
    await uiController.pump(const Duration(milliseconds: 100));
    await uiController.tap(find.text('Stage 6 Links Hub').first);
    await uiController.pump(const Duration(milliseconds: 420));
    final s6Editor = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    // Verify `>>` autocomplete inserts a real internal note link
    final triggerBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'See >>System',
      'marks': <dynamic>[],
    };
    linkHostNote.blocks.add(triggerBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    final triggerCtrl = s6Editor.controller(triggerBlk);
    s6Editor.active = triggerCtrl;
    s6Editor.activeId = triggerBlk['id'] as String;
    triggerCtrl.value = const TextEditingValue(
      text: 'See >>System',
      selection: TextSelection.collapsed(offset: 12),
    );
    await uiController.pump(const Duration(milliseconds: 150));
    final suggestFinder = find.byKey(
      ValueKey('link-suggest-${linkTargetNote.id}'),
    );
    check(
      suggestFinder.evaluate().isNotEmpty,
      'Typing >> triggers internal note link autocomplete',
    );
    await uiController.tap(suggestFinder);
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      triggerCtrl.text == 'See System Architecture ' &&
          (triggerBlk['marks'] as List).any(
            (m) => (m['s'] as String).startsWith('note:${linkTargetNote.id}'),
          ),
      'Selecting a >> suggestion inserts an auto-updating internal note link',
    );
    // Verify Website Preview Card, Compact Link mode & Link Dialog display-mode selector
    s6Editor.addInternalLinkBlock(linkTargetNote.id, displayMode: 'compact');
    await uiController.pump(const Duration(milliseconds: 120));
    final compactBlk = linkHostNote.blocks.firstWhere(
      (b) => b['type'] == 'link' && b['display'] == 'compact',
    );
    check(
      find.byKey(ValueKey('legacy-inline-link-$hostCardBlkId')).evaluate().isNotEmpty &&
          find
              .byKey(ValueKey('legacy-inline-link-${compactBlk['id']}'))
              .evaluate()
              .isNotEmpty,
      'Legacy Card and Compact link blocks both render as inline links',
    );
    // Verify link insertion splits at caret position & drops cursor directly below the link
    final compactIdx = linkHostNote.blocks.indexOf(compactBlk);
    final belowCompact = compactIdx + 1 < linkHostNote.blocks.length
        ? linkHostNote.blocks[compactIdx + 1]
        : null;
    check(
      belowCompact != null &&
          belowCompact['type'] == 'text' &&
          s6Editor.activeId == belowCompact['id'] &&
          s6Editor.focus(belowCompact['id'] as String).hasFocus,
      'Inserting a link at end of text automatically moves focus to a fresh line below it',
    );
    // Test splitting a text block right at the cursor in the middle
    final splitTestBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Above link\nBelow link',
      'marks': <dynamic>[],
    };
    linkHostNote.blocks.add(splitTestBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    final splitCtrl = s6Editor.controller(splitTestBlk);
    s6Editor.active = splitCtrl;
    s6Editor.activeId = splitTestBlk['id'] as String;
    splitCtrl.selection = const TextSelection.collapsed(offset: 10);
    s6Editor.addInternalLinkBlock(linkTargetNote.id, displayMode: 'compact');
    await uiController.pump(const Duration(milliseconds: 150));
    final splitPos = linkHostNote.blocks.indexOf(splitTestBlk);
    final midLinkBlk = splitPos + 1 < linkHostNote.blocks.length
        ? linkHostNote.blocks[splitPos + 1]
        : null;
    final afterSplitBlk = splitPos + 2 < linkHostNote.blocks.length
        ? linkHostNote.blocks[splitPos + 2]
        : null;
    check(
      splitTestBlk['text'] == 'Above link' &&
          midLinkBlk != null &&
          midLinkBlk['type'] == 'link' &&
          afterSplitBlk != null &&
          afterSplitBlk['type'] == 'text' &&
          afterSplitBlk['text'] == 'Below link' &&
          s6Editor.activeId == afterSplitBlk['id'] &&
          s6Editor.focus(afterSplitBlk['id'] as String).hasFocus,
      'Inserting a link in the middle of text places it at the caret and moves cursor below it',
    );
    // Test inserting a link on an empty line places link right there with cursor below
    final emptyLineBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': '',
      'marks': <dynamic>[],
    };
    linkHostNote.blocks.add(emptyLineBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    final emptyIdxBefore = linkHostNote.blocks.indexOf(emptyLineBlk);
    s6Editor.active = s6Editor.controller(emptyLineBlk);
    s6Editor.activeId = emptyLineBlk['id'] as String;
    s6Editor.addInternalLinkBlock(linkTargetNote.id, displayMode: 'compact');
    await uiController.pump(const Duration(milliseconds: 150));
    final insertedAtEmpty = linkHostNote.blocks[emptyIdxBefore];
    final emptyIdxAfter = linkHostNote.blocks.indexOf(emptyLineBlk);
    check(
      insertedAtEmpty['type'] == 'link' &&
          emptyIdxAfter == emptyIdxBefore + 1 &&
          s6Editor.activeId == emptyLineBlk['id'] &&
          s6Editor.focus(emptyLineBlk['id'] as String).hasFocus,
      'Inserting a link on an empty line puts the link at cursor and drops focus underneath',
    );
    // Clean up temporary link-cursor test blocks
    linkHostNote.blocks.remove(insertedAtEmpty);
    linkHostNote.blocks.remove(emptyLineBlk);
    linkHostNote.blocks.remove(afterSplitBlk);
    linkHostNote.blocks.remove(midLinkBlk);
    linkHostNote.blocks.remove(splitTestBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    await screenshot('$path/../stage6-links.png');
    final linkDlgFuture = showLinkDialog(
      context: uiController.element(find.byType(app.Home)),
      lib: lib,
      currentNoteId: linkHostNote.id,
      initialText: 'Folio Docs',
      initialUrl: 'https://example.com',
    );
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      find.byKey(const ValueKey('link-dialog')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('link-url-input')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('link-display-mode')).evaluate().isEmpty,
      'Adding a link (Ctrl+K) does not ask for its display mode',
    );
    await uiController.tap(find.text('Cancel').last);
    await linkDlgFuture;
    await uiController.pump(const Duration(milliseconds: 120));
    // Verify Enter in note title jumps focus cleanly to main body text
    s6Editor.titleFocus.requestFocus();
    await uiController.pump(const Duration(milliseconds: 80));
    final enterResult = s6Editor.titleFocus.onKeyEvent!(
      s6Editor.titleFocus,
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration.zero,
      ),
    );
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      enterResult == KeyEventResult.handled &&
          !s6Editor.titleFocus.hasFocus &&
          s6Editor.focus(hostLinkBlkId).hasFocus,
      'Pressing Enter in the note title jumps focus into the main note text',
    );
    // Verify pasting an image directly from Windows clipboard into editor
    final clipImgOk = await Native.writeClipboardImage(
      base64Encode(imageBytes.buffer.asUint8List()),
    );
    final filesBeforePaste = linkHostNote.blocks
        .where((b) => b['type'] == 'file')
        .length;
    final pastedImgOk = await s6Editor.pasteClipboardAttachment();
    await uiController.pump(const Duration(milliseconds: 120));
    final caretId = s6Editor.activeId;
    final caretIndex = linkHostNote.blocks.indexWhere(
      (b) => b['id'] == caretId,
    );
    check(
      clipImgOk &&
          pastedImgOk &&
          linkHostNote.blocks.where((b) => b['type'] == 'file').length ==
              filesBeforePaste + 1 &&
          caretId != null &&
          caretIndex > 0 &&
          linkHostNote.blocks[caretIndex - 1]['type'] == 'file' &&
          s6Editor.focus(caretId).hasFocus &&
          s6Editor.active?.selection ==
              const TextSelection.collapsed(offset: 0),
      'Pasting an image moves the caret to the paragraph immediately below it',
    );
    // Verify left sidebar tags are flush-left aligned & New Folder dialog offers Make Smart Folder
    final sidebarTagX = uiController
        .getTopLeft(find.byKey(const ValueKey('sidebar-tag-#ideas')))
        .dx;
    check(
      sidebarTagX -
              uiController
                  .getTopLeft(find.byKey(const ValueKey('focus-library')))
                  .dx <
          36,
      'Tags in the left sidebar are aligned to the left edge',
    );
    check(
      find.byTooltip('Create folder').evaluate().isEmpty,
      'The device header no longer duplicates the folder creation menu',
    );
    await uiController.tap(find.byKey(const ValueKey('root-folder-create')));
    await uiController.pump(const Duration(milliseconds: 220));
    check(
      find.byKey(const ValueKey('root-folder-create-ordinary')).evaluate().length == 1 &&
          find.byKey(const ValueKey('root-folder-create-smart')).evaluate().length == 1,
      'The root plus offers a single ordinary/smart folder choice',
    );
    await uiController.tap(find.byKey(const ValueKey('root-folder-create-ordinary')));
    await uiController.pump(const Duration(milliseconds: 220));
    check(
      find.byKey(const ValueKey('new-folder-dialog')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('new-folder-make-smart')).evaluate().isEmpty,
      'Ordinary folder dialog does not duplicate the smart folder choice',
    );
    await uiController.tap(find.text('Cancel').last);
    await uiController.pump(const Duration(milliseconds: 230));
    await uiController.tap(find.byKey(const ValueKey('root-folder-create')));
    await uiController.pump(const Duration(milliseconds: 220));
    await uiController.tap(find.byKey(const ValueKey('root-folder-create-smart')));
    await uiController.pump(const Duration(milliseconds: 240));
    check(
      find.byKey(const ValueKey('smart-folder-dialog')).evaluate().isNotEmpty,
      'Smart folder dialog opens directly from the root plus',
    );
    await uiController.tap(find.text('Cancel').last);
    await uiController.pump(const Duration(milliseconds: 230));
    // Windows sends both KeyData and the corresponding flutter/keyevent
    // payload. Deliver the pair to the actual binding: calling
    // HardwareKeyboard.handleKeyEvent alone bypasses focused Shortcuts.
    Future<bool> sendWindowsKey(
      PhysicalKeyboardKey physical,
      LogicalKeyboardKey logical, {
      required bool down,
    }) async {
      final handledData = ui.PlatformDispatcher.instance.onKeyData!(
        ui.KeyData(
          type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
          physical: physical.usbHidUsage,
          logical: logical.keyId,
          timeStamp: Duration.zero,
          character: null,
          synthesized: false,
        ),
      );
      final raw = SystemChannels.keyEvent;
      final response = Completer<bool>();
      ui.channelBuffers.push(
        raw.name,
        raw.codec.encodeMessage(
          KeyEventSimulator.getKeyData(
            logical,
            physicalKey: physical,
            platform: 'windows',
            isDown: down,
          ),
        ),
        (data) {
          final decoded = raw.codec.decodeMessage(data) as Map?;
          response.complete(decoded?['handled'] == true);
        },
      );
      return (await response.future) || handledData;
    }

    // Enter through Windows' normal keyboard dispatch in the focused editor.
    final quoteTestBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Quoted line 1',
      'quote': true,
      'marks': <dynamic>[],
    };
    linkHostNote.blocks.add(quoteTestBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    final qCtrl = s6Editor.controller(quoteTestBlk);
    final quoteId = quoteTestBlk['id'] as String;
    qCtrl.selection = TextSelection.collapsed(offset: qCtrl.text.length);
    s6Editor.focus(quoteId).requestFocus();
    await uiController.pump(const Duration(milliseconds: 120));

    Future<void> quoteEnter({bool shift = false}) async {
      if (shift) {
        await sendWindowsKey(
          PhysicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.shiftLeft,
          down: true,
        );
      }
      try {
        try {
          if (!await sendWindowsKey(
            PhysicalKeyboardKey.enter,
            LogicalKeyboardKey.enter,
            down: true,
          )) {
            throw StateError('The quote editor did not handle Enter');
          }
        } finally {
          await sendWindowsKey(
            PhysicalKeyboardKey.enter,
            LogicalKeyboardKey.enter,
            down: false,
          );
        }
      } finally {
        if (shift) {
          await sendWindowsKey(
            PhysicalKeyboardKey.shiftLeft,
            LogicalKeyboardKey.shiftLeft,
            down: false,
          );
        }
      }
      await uiController.pump(const Duration(milliseconds: 120));
    }

    for (var i = 0; i < 5; i++) {
      await quoteEnter(shift: true);
    }
    const soft = 'Quoted line 1\n\n\n\n\n';
    check(
      quoteTestBlk['quote'] == true &&
          qCtrl.text == soft &&
          s6Editor.focus(quoteId).hasPrimaryFocus,
      'Repeated Shift+Enter stays in a quote, including on empty lines',
    );
    await quoteEnter();
    check(
      quoteTestBlk['quote'] == true && qCtrl.text == '$soft\n',
      'One ordinary Enter does not exit a quote after soft line breaks',
    );
    await quoteEnter();
    check(
      quoteTestBlk['quote'] == true && qCtrl.text == '$soft\n\n',
      'Two ordinary Enters still stay in the quote',
    );
    await quoteEnter();
    final afterQuoteBlk = linkHostNote.blocks.last;
    check(
      quoteTestBlk['quote'] == true &&
          quoteTestBlk['text'] == soft &&
          afterQuoteBlk['id'] != quoteId &&
          afterQuoteBlk['quote'] != true &&
          afterQuoteBlk['text'] == '' &&
          s6Editor.focus(afterQuoteBlk['id'] as String).hasPrimaryFocus,
      'Three ordinary Enters finish a quote and focus a regular paragraph',
    );
    linkHostNote.blocks.remove(afterQuoteBlk);
    linkHostNote.blocks.remove(quoteTestBlk);
    s6Editor.recordChange();
    await uiController.pump(const Duration(milliseconds: 100));
    // Named internal link: first click moves caret, right-click edits, Ctrl+click navigates.
    final hostCtrl=s6Editor.controller(linkHostNote.blocks.first);
    s6Editor.active=hostCtrl;
    s6Editor.activeId=hostLinkBlkId;
    hostCtrl.selection=const TextSelection.collapsed(offset:40);
    await uiController.pump(const Duration(milliseconds:150));
    final internalChip=find.byKey(ValueKey('link-chip-$hostLinkBlkId-35-${linkTargetNote.id}'));
    check(internalChip.evaluate().isEmpty,'Named link no longer adds a floating action chip');
    final hostField=find.byWidgetPredicate((w)=>w is TextField&&w.controller==hostCtrl);
    await uiController.ensureVisible(hostField);
    await uiController.pump(const Duration(milliseconds:100));
    final hostLink=LinkUtils.extractBlockLinks(linkHostNote.blocks.first).firstWhere((l)=>l.isInternal);
    Future<void> clickHost({bool secondary=false}) async {
      final hostRender=uiController.state<EditableTextState>(find.descendant(of:hostField,
        matching:find.byType(EditableText))).renderEditable;
      final hostBox=hostRender.getBoxesForSelection(TextSelection(
        baseOffset:hostLink.start,extentOffset:hostLink.end)).first;
      final hostPoint=hostRender.localToGlobal(hostBox.toRect().center);
      final mouse=await uiController.createGesture(kind:ui.PointerDeviceKind.mouse,
        buttons:secondary?kSecondaryMouseButton:1);
      await mouse.down(hostPoint);
      await mouse.up();
      await uiController.pump(const Duration(milliseconds:200));
    }
    await clickHost();
    check(find.byKey(const ValueKey('link-dialog')).evaluate().isEmpty &&
      hostCtrl.selection.isCollapsed,
      'Plain native Windows click moves the caret without opening a link dialog');
    await clickHost(secondary:true);
    check(find.text('Edit link…').evaluate().isNotEmpty,
      'Native Windows right click offers link editing');
    await uiController.tap(find.text('Edit link…'));
    await uiController.pump(const Duration(milliseconds:200));
    check(find.byKey(const ValueKey('link-dialog')).evaluate().isNotEmpty,
      'Native Windows right-click edit action opens the link editor');
    Navigator.of(uiController.element(find.byKey(const ValueKey('link-dialog')))).pop();
    await uiController.pump(const Duration(milliseconds:200));
    await sendWindowsKey(PhysicalKeyboardKey.controlLeft,LogicalKeyboardKey.controlLeft,down:true);
    try { await clickHost(); } finally {
      await sendWindowsKey(PhysicalKeyboardKey.controlLeft,LogicalKeyboardKey.controlLeft,down:false);
    }
    await uiController.pump(const Duration(milliseconds:250));
    check(uiController.state<NoteEditorState>(find.byType(NoteEditor)).note.id==linkTargetNote.id,
      'Native Windows Ctrl+click navigates to the named internal link target');
    check(
      find.byKey(const ValueKey('nav-back')).evaluate().isEmpty &&
          find.byKey(const ValueKey('nav-forward')).evaluate().isEmpty,
      'The title bar no longer shows the history buttons',
    );
    Future<void> historyShortcut({required bool forward}) async {
      final current = uiController.state<NoteEditorState>(find.byType(NoteEditor));
      current.titleFocus.requestFocus();
      await uiController.pump(const Duration(milliseconds: 100));
      if (!current.titleFocus.hasPrimaryFocus) {
        throw StateError('History QA could not focus the note title');
      }
      final arrow = forward ? PhysicalKeyboardKey.arrowRight : PhysicalKeyboardKey.arrowLeft;
      final logical = forward ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft;
      await sendWindowsKey(PhysicalKeyboardKey.altLeft, LogicalKeyboardKey.altLeft, down: true);
      try {
        try {
          if (!await sendWindowsKey(arrow, logical, down: true)) {
            throw StateError('Windows Alt+${logical.keyLabel} was not handled');
          }
        } finally {
          await sendWindowsKey(arrow, logical, down: false);
        }
      } finally {
        await sendWindowsKey(PhysicalKeyboardKey.altLeft, LogicalKeyboardKey.altLeft, down: false);
      }
    }
    await historyShortcut(forward: false);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      uiController.state<NoteEditorState>(find.byType(NoteEditor)).note.id ==
          linkHostNote.id,
      'Alt+Left navigates to the previous note in history',
    );
    await historyShortcut(forward: true);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      uiController.state<NoteEditorState>(find.byType(NoteEditor)).note.id ==
          linkTargetNote.id,
      'Alt+Right returns to the linked note in history',
    );
    // Deleted targets remain clearly distinguishable in the inline rendering.
    lib.trash(linkTargetNote);
    await historyShortcut(forward: false);
    await uiController.pump(const Duration(milliseconds: 200));
    final brokenEditor=uiController.state<NoteEditorState>(find.byType(NoteEditor));
    final brokenCtrl=brokenEditor.controller(linkHostNote.blocks.first);
    final brokenField=find.byWidgetPredicate((w)=>w is TextField&&w.controller==brokenCtrl);
    final brokenRender=uiController.state<EditableTextState>(find.descendant(
      of:brokenField,matching:find.byType(EditableText))).renderEditable;
    final brokenScheme=Theme.of(uiController.element(brokenField)).colorScheme;
    bool brokenSpan=false;
    (brokenRender.text as TextSpan).visitChildren((span) {
      if(span is TextSpan &&
          span.style?.decoration?.contains(TextDecoration.lineThrough)==true &&
          span.style?.decorationColor==brokenScheme.error) brokenSpan=true;
      return true;
    });
    check(
      brokenEditor.note.id==linkHostNote.id && brokenSpan &&
          LinkUtils.extractBlockLinks(linkHostNote.blocks.first)
            .any((link)=>link.noteId==linkTargetNote.id),
      'Links to deleted target notes display a clear inline broken-link indicator',
    );
    final brokenLink=LinkUtils.extractBlockLinks(linkHostNote.blocks.first)
      .firstWhere((link)=>link.noteId==linkTargetNote.id);
    final brokenPoint=brokenRender.localToGlobal(brokenRender.getBoxesForSelection(
      TextSelection(baseOffset:brokenLink.start,extentOffset:brokenLink.end)).first.toRect().center);
    await sendWindowsKey(PhysicalKeyboardKey.controlLeft,LogicalKeyboardKey.controlLeft,down:true);
    try {
      final mouse=await uiController.createGesture(kind:ui.PointerDeviceKind.mouse);
      await mouse.down(brokenPoint);
      await mouse.up();
      await uiController.pump(const Duration(milliseconds:200));
    } finally {
      await sendWindowsKey(PhysicalKeyboardKey.controlLeft,LogicalKeyboardKey.controlLeft,down:false);
    }
    check(find.text('Restore & Open').evaluate().isNotEmpty,
      'Ctrl+click on broken inline link offers existing restore or remove actions');
    Navigator.of(uiController.element(find.text('Restore & Open'))).pop();
    await uiController.pump(const Duration(milliseconds:200));
    await historyShortcut(forward: true);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      uiController.state<NoteEditorState>(find.byType(NoteEditor)).note.id ==
          linkHostNote.id,
      'Alt+Right does not open a deleted history target',
    );
    // Native Windows Quick Note floating window, TopMost, Hide, Hot Corner & Browser Capture
    final qnCount = await Native.openQuickNote();
    await uiController.pump(const Duration(milliseconds: 600));
    final qnInfoOpen = await Native.getQuickNoteInfo();
    final qnToggleHidden = await Native.tryCall('qaToggleQuickNote');
    final qnAfterToggleHidden = await Native.getQuickNoteInfo();
    final qnToggleShown = await Native.tryCall('qaToggleQuickNote');
    final qnAfterToggleShown = await Native.getQuickNoteInfo();
    final qnMinimized = await Native.tryCall('qaMinimizeQuickNote');
    final qnAfterMinimized = await Native.getQuickNoteInfo();
    final qnRestoreMinimized = await Native.tryCall('qaToggleQuickNote');
    final qnAfterRestoreMinimized = await Native.getQuickNoteInfo();
    final qnToggleCount = await Native.getWindowInfo();
    check(
      qnToggleHidden == true && qnAfterToggleHidden?['visible'] == false &&
      qnToggleShown == true && qnAfterToggleShown?['visible'] == true &&
      qnMinimized == true && qnAfterMinimized?['visible'] == false &&
      qnRestoreMinimized == true && qnAfterRestoreMinimized?['visible'] == true &&
      qnToggleCount?['windowCount'] == 2,
      'Quick Note native hotkey path waits for save and toggles the same window, including restore from minimized',
    );
    final qnRapid = await Future.wait([
      Native.tryCall('qaToggleQuickNote'),
      Native.tryCall('qaToggleQuickNote'),
    ]);
    final qnRapidInfo = await Native.getQuickNoteInfo();
    final qnRapidCount = await Native.getWindowInfo();
    check(qnRapid.first == true && qnRapidCount?['windowCount'] == 2,
      'Rapid Quick Note hotkey toggles never duplicate the editor');
    if (qnRapidInfo?['visible'] != true) {
      await Native.tryCall('qaToggleQuickNote');
    }
    final topMostOff = await Native.setQuickNoteTopMost(false);
    final topMostOn = await Native.setQuickNoteTopMost(true);
    final hiddenOk = await Native.hideQuickNote();
    await uiController.pump(const Duration(milliseconds: 200));
    final qnInfoHidden = await Native.getQuickNoteInfo();
    await Native.configureQuickNote(
      hotCorner: 'bottomRight',
      hotkey: 'Ctrl+Alt+Q',
    );
    final qnInfoCfg = await Native.getQuickNoteInfo();
    await Native.configureQuickNote(hotCorner: 'off', hotkey: 'Ctrl+Alt+Q');
    final browserCtx = await Native.captureBrowserContext();
    final qnClosed = await Native.closeQuickNote();
    await uiController.pump(const Duration(milliseconds: 300));
    final qnAfterClose = await Native.getWindowInfo();
    check(
      qnCount == 2 &&
          qnInfoOpen?['visible'] == true &&
          !topMostOff &&
          topMostOn &&
          hiddenOk &&
          qnInfoHidden?['visible'] == false &&
          qnInfoCfg?['hotCorner'] == 'bottomRight' &&
          browserCtx.containsKey('sourceWindow') &&
          qnClosed &&
          qnAfterClose?['windowCount'] == 1,
      'Windows Quick Note launches, toggles Always-on-Top, hides cleanly, configures hot corner, captures browser context, and closes',
    );
    await lib.purge(linkHostNote);
    await lib.purge(linkTargetNote);
    for (final qn
        in lib.notes
            .where((x) => !x.purged && x.folder == SystemFolders.quickNotes)
            .toList()) {
      await lib.purge(qn);
    }
    await uiController.pump(const Duration(milliseconds: 200));
    await uiController.tap(find.text(n.title).first);
    await uiController.pump(const Duration(milliseconds: 420));
    await lib.preference('theme', 'dark');
    await lib.preference('language', 'ru');
    await uiController.pump(const Duration(milliseconds: 350));
    final localizedCompose = find.byKey(const ValueKey('notes-compose'));
    final localizedComposeTooltip = find.byTooltip('Новая заметка');
    check(
      localizedCompose.hitTestable().evaluate().isNotEmpty &&
          (find.ancestor(of: localizedCompose, matching: localizedComposeTooltip)
                  .evaluate().isNotEmpty ||
              find.descendant(of: localizedCompose, matching: localizedComposeTooltip)
                  .evaluate().isNotEmpty) &&
          find.byTooltip('Скрыть библиотеку').hitTestable().evaluate().isNotEmpty,
      'Russian labels appear on the visible independent New Note and library controls',
    );
    await uiController.tap(find.byKey(const ValueKey('workspace-more-menu')));
    await uiController.pump(const Duration(milliseconds: 350));
    final localizedOptions = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String>,
    );
    final localizedValues = localizedOptions.evaluate()
        .map((element) => (element.widget as PopupMenuItem<String>).value).toList();
    final localizedSettings = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String> && widget.value == 'settings',
    );
    check(
      localizedValues.join(',') == 'quick_note,join_collaboration,settings' &&
          find.byKey(const ValueKey('workspace-new-note')).evaluate().isEmpty &&
          find.byKey(const ValueKey('workspace-folders-visibility')).evaluate().isEmpty &&
          find.descendant(of: localizedSettings, matching: find.text('Настройки'))
              .hitTestable().evaluate().isNotEmpty,
      'Russian Windows workspace menu retains the three localized nonduplicate actions',
    );
    Navigator.of(uiController.element(localizedSettings)).pop();
    await uiController.pump(const Duration(milliseconds: 250));
    await screenshot('$path/../russian-dark.png');
    await Native.call('testWindowSize', {'width': 490, 'height': 900});
    await uiController.pump(const Duration(milliseconds: 250));
    await screenshot('$path/../phone.png');
    check(
      find.byType(NoteEditor).evaluate().isNotEmpty,
      'Narrow layout retains the selected note',
    );
    await tapEditorTool('focus-insert');
    check(
      find.byKey(const ValueKey('focus-draw')).hitTestable().evaluate().isNotEmpty &&
          find.byKey(const ValueKey('editor-text-tools')).evaluate().isEmpty,
      'Drawing is in the compact Insert menu on the phone toolbar',
    );
    await tapEditorTool('focus-draw');
    for (
      var frame = 0;
      frame < 12 && find.byType(InkSheet).evaluate().isEmpty;
      frame++
    ) {
      await uiController.pump(const Duration(milliseconds: 100));
    }
    check(
      find.byType(InkSheet).evaluate().isNotEmpty,
      'Drawing opens from the Focus toolbar on a phone',
    );
    await screenshot('$path/../phone-drawing.png');
    await uiController.tap(find.text('Готово').last);
    await uiController.pump(const Duration(milliseconds: 300));
    check(
      find.byType(InkSheet).evaluate().isEmpty,
      'Drawing can be saved and closed at phone width',
    );
    await uiController.tap(find.byTooltip('Заметки'));
    final visibleListMenu = find
        .byKey(const ValueKey('list-more-menu'))
        .hitTestable();
    bool phoneListShown() =>
        visibleListMenu.evaluate().isNotEmpty &&
        find.byType(NoteEditor).hitTestable().evaluate().isEmpty;
    for (var frame = 0; frame < 12 && !phoneListShown(); frame++) {
      await uiController.pump(const Duration(milliseconds: 100));
    }
    check(
      phoneListShown(),
      'Phone back navigation returns from editor to the notes list',
    );
    await screenshot('$path/../phone-list.png');
    await uiController.longPress(find.text(n.title));
    await uiController.pump(const Duration(milliseconds: 400));
    check(
      find.byKey(const ValueKey('list-select-done-pill')).evaluate().isNotEmpty,
      'Phone long press selects a note without opening its context menu',
    );
    await uiController.drag(
      find.byKey(ValueKey('swipe-${n.id}')),
      const Offset(95, 0),
    );
    await uiController.pump(const Duration(milliseconds: 400));
    await uiController.tap(find.byKey(ValueKey('swipe-pin-${n.id}')));
    await uiController.pump(const Duration(milliseconds: 400));
    check(
      !n.pinned && find.text('Сегодня').evaluate().isNotEmpty,
      'Swiping a selected note can unpin it and regroup it by date',
    );
    await uiController.tap(find.byKey(const ValueKey('back-to-folders')));
    await uiController.pump(const Duration(milliseconds: 400));
    check(
      find.byKey(const ValueKey('focus-bottom-nav')).evaluate().isNotEmpty,
      'Phone back navigation opens the grouped folders screen',
    );
    await screenshot('$path/../phone-folders.png');
    // Stage 6.4: Folder three-dots button is hidden on phone; long-press opens bottom sheet
    final phoneTestFolder = lib.folders
        .where((f) => f.id != 'notes')
        .firstOrNull;
    if (phoneTestFolder != null) {
      check(
        find
            .byKey(ValueKey('folder-dots-${phoneTestFolder.id}'))
            .evaluate()
            .isEmpty,
        'Three-dot folder menu button is hidden on mobile/touch layout',
      );
      final folderTextFinder = find.text(phoneTestFolder.name);
      if (folderTextFinder.evaluate().isNotEmpty) {
        await uiController.ensureVisible(folderTextFinder.first);
        await uiController.pump(const Duration(milliseconds: 120));
        final heldFolder = await uiController.startGesture(
          uiController.getCenter(folderTextFinder.first),
        );
        await uiController.pump(const Duration(milliseconds: 850));
        await uiController.pump(const Duration(milliseconds: 350));
        final hasSheet =
            find
                .byKey(const ValueKey('folder-sheet-rename'))
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(const ValueKey('folder-sheet-delete'))
                .evaluate()
                .isNotEmpty;
        check(
          hasSheet,
          'Holding a folder on mobile opens the settings bottom sheet before release',
        );
        await heldFolder.up();
        if (hasSheet) {
          Navigator.of(uiController.element(find.byType(app.Home))).pop();
          await uiController.pump(const Duration(milliseconds: 300));
        }
      }
    }
    // Stage 6.4: Bidirectional phone swipes (Folders -> List -> Last Note -> List)
    await uiController.fling(
      find.byType(app.Home),
      const Offset(-260, 0),
      1200,
    );
    await uiController.pump(const Duration(milliseconds: 400));
    check(
      find.text('Все заметки').evaluate().isNotEmpty &&
          find.byType(NoteEditor).evaluate().isEmpty,
      'Swiping left on Folders opens the notes list',
    );
    await uiController.fling(
      find.byKey(const ValueKey('mobile-edge-forward')),
      const Offset(-220, 0),
      1200,
    );
    await uiController.pump(const Duration(milliseconds: 400));
    check(
      find.byType(NoteEditor).evaluate().isNotEmpty,
      'Swiping left from the right edge of the notes list opens the last opened note',
    );
    // Stage 6.4: Android IME Enter in title (onChanged newline fallback) moves focus & trailing text to body
    final phoneEd = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    final origTitle = phoneEd.note.title;
    final firstTextBlk = phoneEd.note.blocks
        .where((b) => b['type'] == 'text' || b['type'] == 'check')
        .firstOrNull;
    final origFirstText = firstTextBlk?['text'] as String? ?? '';
    final origFirstMarks = List<Map<String, dynamic>>.from(
      (firstTextBlk?['marks'] as List? ?? const []).map(
        (m) => Map<String, dynamic>.from(m as Map),
      ),
    );
    phoneEd.titleFocus.requestFocus();
    await uiController.pump(const Duration(milliseconds: 80));
    phoneEd.handleTitleEnterFromInput('$origTitle\nIME body line');
    await uiController.pump(const Duration(milliseconds: 180));
    final updatedFirstTextBlk = phoneEd.note.blocks
        .where((b) => b['type'] == 'text' || b['type'] == 'check')
        .firstOrNull;
    final imeMovedBody =
        phoneEd.note.title == origTitle &&
        updatedFirstTextBlk != null &&
        (updatedFirstTextBlk['text'] as String? ?? '').startsWith(
          'IME body line',
        );
    check(
      imeMovedBody,
      'Android IME Enter in title cleanly splits trailing text into the body and moves focus',
    );
    // Restore original text & marks before formatting screenshot
    if (firstTextBlk != null) {
      firstTextBlk['text'] = origFirstText;
      firstTextBlk['marks'] = origFirstMarks;
      final fc = phoneEd.controller(firstTextBlk);
      fc.marks = List<Map<String, dynamic>>.from(origFirstMarks);
      fc.text = origFirstText;
    }
    phoneEd.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    // Stage 6.4: LinkMetadataFetcher HTML OpenGraph + entity decoding (Auto Link Title)
    final parsedMeta = LinkMetadataFetcher.parseHtmlMetadata(
      '<html><head><title>Fallback</title>'
      '<meta property="og:title" content="&laquo;MANGOnotes&raquo; &mdash; заметки">'
      '<meta property="og:description" content="Быстрые &amp; красивые заметки">'
      '</head><body></body></html>',
      url: 'https://mangonotes.app/docs',
    );
    check(
      parsedMeta['title'] == '«MANGOnotes» — заметки' &&
          parsedMeta['description'] == 'Быстрые & красивые заметки',
      'LinkMetadataFetcher parses OpenGraph title, description, and HTML entities',
    );
    // Verify collapsible heading chevron is always visible and tappable on mobile/Android (no hover required)
    final mobileHeadBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Mobile Section',
      'marks': [
        {'a': 0, 'b': 14, 's': 'heading'},
      ],
    };
    final mobileChildBlk = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': 'Hidden under mobile heading',
      'marks': <dynamic>[],
    };
    phoneEd.note.blocks.addAll([mobileHeadBlk, mobileChildBlk]);
    phoneEd.recordChange();
    await uiController.pump(const Duration(milliseconds: 200));
    final mobileChevronFinder = find.byKey(
      ValueKey('collapse-${mobileHeadBlk['id']}'),
    );
    await uiController.ensureVisible(mobileChevronFinder);
    await uiController.pump(const Duration(milliseconds: 120));
    final chevronWidth = uiController.getSize(mobileChevronFinder).width;
    await uiController.tap(mobileChevronFinder);
    await uiController.pump(const Duration(milliseconds: 200));
    check(
      chevronWidth > 16 &&
          mobileHeadBlk['collapsed'] == true &&
          find.text('Hidden under mobile heading').evaluate().isEmpty,
      'Mobile/Android headings show a visible collapse chevron without hover and hide content on tap',
    );
    phoneEd.note.blocks.remove(mobileChildBlk);
    phoneEd.note.blocks.remove(mobileHeadBlk);
    phoneEd.recordChange();
    await uiController.pump(const Duration(milliseconds: 120));
    await tapEditorTool('focus-format');
    check(
      find.byKey(const ValueKey('focus-style-heading')).evaluate().isNotEmpty &&
          find.text('Заголовок').evaluate().isNotEmpty,
      'Phone editor opens the localized style menu',
    );
    await screenshot('$path/../phone-formatting.png');
    await uiController.tapAt(const Offset(5, 65));
    await uiController.pump(const Duration(milliseconds: 300));
    // Stage 6.4: Swipe right from left edge of Editor returns to List
    await uiController.fling(
      find.byKey(const ValueKey('mobile-edge-back')),
      const Offset(240, 0),
      1200,
    );
    for (var frame = 0; frame < 12 && !phoneListShown(); frame++) {
      await uiController.pump(const Duration(milliseconds: 100));
    }
    check(
      phoneListShown(),
      'Swiping right from the left edge of the phone editor returns to the notes list',
    );
    final tabletDpr = View.of(
      uiController.element(find.byType(app.Home)),
    ).devicePixelRatio;
    await Native.call('testWindowSize', {
      'width': (940 * tabletDpr).round(),
      'height': (720 * tabletDpr).round(),
    });
    await uiController.pump(const Duration(milliseconds: 250));
    check(
      find.byKey(const ValueKey('sidebar-divider')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('list-divider')).evaluate().isNotEmpty &&
          find.byKey(const ValueKey('focus-notes-column')).evaluate().isNotEmpty &&
          find.byType(NoteEditor).evaluate().isNotEmpty,
      'Tablet width uses three full-height columns without squeezing in an outline',
    );
    await screenshot('$path/../tablet.png');
    await Native.call('testWindowSize', {'width': 450, 'height': 650});
    await uiController.pump(const Duration(milliseconds: 250));
    await screenshot('$path/../compact.png');
    // Real Windows OLE host, with a synthesized CF_HDROP from test fixtures
    // (no physical mouse events and no files taken from the user's library).
    await Native.call('testWindowSize', {
      'width': (1260 * tabletDpr).round(),
      'height': (780 * tabletDpr).round(),
    });
    final dropNote = lib.create(n.folder)..title = 'QA drag/drop destination';
    final otherDropNote = lib.create(n.folder)
      ..title = 'QA drag/drop other note';
    lib.changed(dropNote);
    lib.changed(otherDropNote);
    await uiController.pump(const Duration(milliseconds: 350));
    Future<void> selectDropNote(Note target) async {
      final tile = find.byKey(ValueKey('swipe-${target.id}'));
      await uiController.ensureVisible(tile);
      await uiController.pump(const Duration(milliseconds: 100));
      await uiController.tap(tile);
      await uiController.pump(const Duration(milliseconds: 300));
      check(
        uiController.state<NoteEditorState>(find.byType(NoteEditor)).note.id ==
            target.id,
        'Synthetic native drag QA selected ${target.title}',
      );
    }

    await selectDropNote(dropNote);
    final dropPdf = File('$path\\QA dropped document.pdf');
    final dropImage = File('$path\\QA dropped image.png');
    final dropText = File('$path\\QA dropped text.txt');
    await dropPdf.writeAsBytes(base64Decode(_onePagePdf()));
    await dropImage.writeAsBytes(imageBytes.buffer.asUint8List());
    await dropText.writeAsString('isolated drag-and-drop fixture');
    final paths = [dropPdf.path, dropImage.path, dropText.path];
    final dropFeedback = find.byKey(const ValueKey('note-file-drop-feedback'));
    Future<bool> simulateDrop(String phase) async =>
        await Native.call('testFileDrop', {'phase': phase, 'paths': paths}) ==
        true;
    check(
      await simulateDrop('hover'),
      'The Windows OLE host accepts a file drag over the open editor',
    );
    await uiController.pump(const Duration(milliseconds: 120));
    check(
      dropFeedback.evaluate().isNotEmpty,
      'The native file drag highlights the drop target',
    );
    await selectDropNote(otherDropNote);
    check(
      !await simulateDrop('continue') &&
          dropNote.blocks.every((b) => b['type'] != 'file') &&
          otherDropNote.blocks.every((b) => b['type'] != 'file'),
      'Changing the selected note before releasing a file drag rejects the stale OLE drop',
    );
    await selectDropNote(dropNote);
    check(
      await simulateDrop('drop'),
      'The native Windows OLE host accepts multiple file paths',
    );
    for (
      var frame = 0;
      frame < 20 &&
          dropNote.blocks.where((b) => b['type'] == 'file').length < 3;
      frame++
    ) {
      await uiController.pump(const Duration(milliseconds: 100));
    }
    final dropped = dropNote.blocks.where((b) => b['type'] == 'file').toList();
    check(
      dropped.map((b) => b['name']).join('|') ==
              'QA dropped document.pdf|QA dropped image.png|QA dropped text.txt' &&
          dropFeedback.evaluate().isEmpty,
      'The editor inserts dropped PDF, image and text files as one ordered batch',
    );
    await lib.flush();
    final droppedRead = Library();
    try {
      await droppedRead.open(directory: path);
      final persistedDrop = droppedRead.notes.firstWhere(
        (note) => note.id == dropNote.id,
      );
      final types = persistedDrop.blocks
          .where((b) => b['type'] == 'file')
          .map((b) => b['mime'])
          .join('|');
      check(
        types == 'application/pdf|image/png|text/plain',
        'Dropped files survive storage with the correct MIME types',
      );
    } finally {
      droppedRead.dispose();
    }
    final dragEditor = uiController.state<NoteEditorState>(
      find.byType(NoteEditor),
    );
    dragEditor.undo();
    await uiController.pump(const Duration(milliseconds: 150));
    check(
      dropNote.blocks.every((b) => b['type'] != 'file'),
      'One Undo removes the entire attachment batch',
    );
    dropNote.locked = true;
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 180));
    check(
      !await simulateDrop('drop'),
      'A locked note does not accept a native file drop',
    );
    dropNote.locked = false;
    lib.notifyListeners();
    await uiController.pump(const Duration(milliseconds: 120));
    // Exercise global search and explicit row picking in the actual Windows
    // app surface using only this QA library. Input is injected through its
    // real search field, then selection is driven with pointer gestures.
    final pickNote = lib.create(n.folder)..title = 'QA Поиск ЁЖ NativePick';
    pickNote.blocks = [
      {'id':'qa-pick-first','type':'text','list':'number','text':'ЁЖ NativePick first',
       'marks':[{'a':0,'b':2,'s':'bold'}]},
      {'id':'qa-pick-keep','type':'check','done':true,'text':'Keep checked','marks':[]},
      {'id':'qa-pick-last','type':'check','done':false,'text':'NativePick last','marks':[]},
    ];
    lib.changed(pickNote);
    await uiController.pump(const Duration(milliseconds: 220));
    final searchField = find.byKey(const ValueKey('focus-search'));
    await uiController.tap(searchField);
    final input = uiController.widget<TextField>(searchField);
    input.controller!.text = 'ёж nativepick';
    input.onChanged!('ёж nativepick');
    await uiController.pump(const Duration(milliseconds: 220));
    await selectDropNote(pickNote);
    final pickEditor = uiController.state<NoteEditorState>(find.byType(NoteEditor));
    final pickCtrl = pickEditor.controller(pickNote.blocks.first);
    final pickField = find.byWidgetPredicate((w) => w is TextField && w.controller == pickCtrl);
    final pickEditable = uiController.state<EditableTextState>(
      find.descendant(of: pickField, matching: find.byType(EditableText))).renderEditable;
    bool hasSearchPaint(RenderEditable r) => (r.text as TextSpan).children!.whereType<TextSpan>().any(
      (s) => s.text == 'ЁЖ' && s.style?.backgroundColor != null &&
          s.style?.fontWeight == FontWeight.w700);
    check(hasSearchPaint(pickEditable),
      'Native Windows global search highlights matched Cyrillic in bold note text');
    input.controller!.clear();
    input.onChanged!('');
    await uiController.pump(const Duration(milliseconds: 180));
    check(!hasSearchPaint(pickEditable), 'Clearing native global search removes transient text highlight');
    final pickSnapshot = jsonEncode(pickNote.blocks);
    final pickBox = pickEditable.getBoxesForSelection(
      const TextSelection(baseOffset:0,extentOffset:2)).first;
    final pickMouse = await uiController.createGesture(kind:ui.PointerDeviceKind.mouse, buttons:kSecondaryMouseButton);
    await pickMouse.down(pickEditable.localToGlobal(pickBox.toRect().center));
    await pickMouse.up();
    await uiController.pump(const Duration(milliseconds:180));
    final pickMenu = uiController.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar));
    final pickAction = pickMenu.buttonItems!.where((i) => i.label=='Выбрать пункты…' || i.label=='Select items…').firstOrNull;
    check(pickAction != null, 'Windows secondary menu offers explicit list-item selection');
    pickAction?.onPressed?.call();
    await uiController.pump(const Duration(milliseconds:180));
    await uiController.tap(find.byKey(const ValueKey('pick-list-item-qa-pick-last')));
    await uiController.pump(const Duration(milliseconds:120));
    check(jsonEncode(pickNote.blocks)==pickSnapshot, 'Picking a checklist row does not toggle completion');
    await uiController.tap(find.byKey(const ValueKey('delete-selected-list-items')));
    await uiController.pump(const Duration(milliseconds:180));
    check(pickNote.blocks.single['id']=='qa-pick-keep' && pickNote.blocks.single['done']==true,
      'Native Windows deletes only explicitly picked nonadjacent list items');
    pickEditor.undo();
    await uiController.pump(const Duration(milliseconds:180));
    check(jsonEncode(pickNote.blocks)==pickSnapshot, 'Native Windows undo restores picked items and formatting');

    // Windows COM spelling results through the actual editor secondary-click
    // route. No user library data is used; this Note is not added to lib.notes.
    final spellFixture = Note(id: 'native-spelling-menu', blocks: [
      {'id':'spell-body','type':'text','text':'speling speling превет ашибка',
       'marks':[{'a':8,'b':15,'s':'bold'}]},
    ]);
    runApp(MaterialApp(theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(body: NoteEditor(note: spellFixture, lib: lib, changed: () {}))));
    await uiController.pump(const Duration(milliseconds: 300));
    final spellEditor = uiController.state<NoteEditorState>(find.byType(NoteEditor));
    final spellCtrl=spellEditor.controller(spellFixture.blocks.single);
    final nativeSuggestions=await Native.spellCheck(spellCtrl.text,lang:'en-US',dictionary:lib.customDictionary);
    final enIssue=nativeSuggestions.where((i)=>i['start']==8 &&
      (i['suggestions'] as List? ?? []).isNotEmpty).firstOrNull;
    if (enIssue != null) {
      final enReplacement=(enIssue['suggestions'] as List).first as String;
      spellCtrl.setSpellingIssues(spellCtrl.text,nativeSuggestions);
      await uiController.pump();
      final field=find.byWidgetPredicate((w)=>w is TextField&&w.controller==spellCtrl);
      final render=uiController.state<EditableTextState>(find.descendant(of:field,
        matching:find.byType(EditableText))).renderEditable;
      final box=render.getBoxesForSelection(const TextSelection(baseOffset:8,extentOffset:15)).first;
      final mouse=await uiController.createGesture(kind:ui.PointerDeviceKind.mouse,buttons:kSecondaryMouseButton);
      await mouse.down(render.localToGlobal(box.toRect().center));
      await mouse.up();
      await uiController.pump(const Duration(milliseconds: 180));
      final menu=uiController.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar));
      final item=menu.buttonItems!.where((i)=>i.label==enReplacement).firstOrNull;
      check(item!=null,'Actual Windows English COM suggestion appears on secondary click');
      item?.onPressed?.call();
      await uiController.pump(const Duration(milliseconds: 160));
      check(spellCtrl.text=='speling $enReplacement превет ашибка' &&
        spellCtrl.marks.any((m)=>m['s']=='bold'&&m['a']==8&&m['b']==8+enReplacement.length),
        'Windows secondary click replaces only its checked occurrence and preserves formatting');
      spellEditor.undo();
      await uiController.pump(const Duration(milliseconds: 160));
      check(spellFixture.blocks.single['text']=='speling speling превет ашибка',
        'One undo restores native spelling correction');
    } else {
      stdout.writeln('Native spelling menu EN: no OS suggestions returned for fixture; Flutter gesture regression covers the menu.');
    }
    final ruIssue=nativeSuggestions.where((i)=>(i['word'] as String? ?? '').contains(RegExp(r'[А-Яа-яЁё]')) &&
      (i['suggestions'] as List? ?? []).isNotEmpty).firstOrNull;
    if (ruIssue != null) {
      final current=spellEditor.controller(spellFixture.blocks.single);
      current.setSpellingIssues(current.text,nativeSuggestions);
      await uiController.pump();
      final start=(ruIssue['start'] as num).toInt();
      final end=start+(ruIssue['length'] as num).toInt();
      final replacement=(ruIssue['suggestions'] as List).first as String;
      final render=uiController.state<EditableTextState>(find.descendant(of:
        find.byWidgetPredicate((w)=>w is TextField&&w.controller==current),
        matching:find.byType(EditableText))).renderEditable;
      final box=render.getBoxesForSelection(TextSelection(baseOffset:start,extentOffset:end)).first;
      final mouse=await uiController.createGesture(kind:ui.PointerDeviceKind.mouse,buttons:kSecondaryMouseButton);
      await mouse.down(render.localToGlobal(box.toRect().center));
      await mouse.up();
      await uiController.pump(const Duration(milliseconds:180));
      final menu=uiController.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar));
      final item=menu.buttonItems!.where((i)=>i.label==replacement).firstOrNull;
      check(item!=null,'Actual Windows Russian COM suggestion appears on secondary click');
      final old=current.text;
      item?.onPressed?.call();
      await uiController.pump(const Duration(milliseconds:160));
      check(current.text==old.replaceRange(start,end,replacement),
        'Actual Windows Russian correction replaces only selected occurrence');
    } else {
      stdout.writeln('Native spelling menu RU: no OS suggestions returned for fixture; Flutter gesture regression covers Russian menu.');
    }
    check(errors.isEmpty, 'No Flutter rendering or layout exceptions');
  } catch (e, stack) {
    failures.add('$e\n$stack');
  }
  await lib.flush();
  await File('$path/../results.json').writeAsString(
    const JsonEncoder.withIndent(
      '  ',
    ).convert({'passed': reports, 'failed': failures, 'flutterErrors': errors}),
  );
  await Native.call('quit');
}

Future<void> screenshot(String path) async {
  await WidgetsBinding.instance.endOfFrame;
  final boundary =
      app.captureKey.currentContext!.findRenderObject()
          as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1.5);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  await File(path).writeAsBytes(bytes!.buffer.asUint8List());
}

// An independently generated one-page blank PDF. Offsets are ASCII byte counts.
String _onePagePdf() {
  const objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] '
        '/Resources <<>> /Contents 4 0 R >>',
    '<< /Length 0 >>\nstream\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 5\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write('trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return base64Encode(ascii.encode(pdf.toString()));
}
