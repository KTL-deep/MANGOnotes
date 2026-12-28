import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/voice_note.dart';
import 'package:folio/ui/optional_transcription.dart';
import 'package:folio/data/webdav_incremental.dart' as dav;
import 'package:folio/data/attachment_store.dart';
import 'package:folio/data/notes_backup.dart';

// A tiny silence-only WAV fixture, not a human recording or music.
String silence() {
  const sampleCount = 800;
  final bytes = ByteData(44 + sampleCount * 2);
  void ascii(int start, String v) {
    for (var i = 0; i < v.length; i++)
      bytes.setUint8(start + i, v.codeUnitAt(i));
  }

  ascii(0, 'RIFF');
  bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, 8000, Endian.little);
  bytes.setUint32(28, 16000, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  bytes.setUint32(40, sampleCount * 2, Endian.little);
  return base64Encode(bytes.buffer.asUint8List());
}

class FakeVoice extends VoiceAudioBackend {
  bool deny = false,
      fail = false,
      recording = false,
      ready = false,
      loading = false;
  int starts = 0,
      cancels = 0,
      finishes = 0,
      loads = 0,
      releases = 0,
      position = 0;
  bool playing = false;
  String? captureToken, playerToken;
  @override
  bool get supported => true;
  @override
  Future<bool> startCapture(String session) async {
    starts++;
    if (deny) return false;
    if (fail) throw StateError('failed');
    captureToken = session;
    recording = true;
    return true;
  }

  @override
  Future<VoiceCaptureStatus> captureStatus(String session) async => (
    recording: session == captureToken && recording,
    ready: session == captureToken && ready,
    durationMs: 1200,
  );
  @override
  Future<VoiceClip?> finishCapture(String session) async {
    finishes++;
    if (session != captureToken) return null;
    recording = ready = false;
    captureToken = null;
    return (data: silence(), durationMs: 1200);
  }

  @override
  Future<void> cancelCapture(String session) async {
    cancels++;
    if (captureToken == session) {
      recording = ready = false;
      captureToken = null;
    }
  }

  @override
  Future<VoicePlaybackStatus> loadPlayback(
    String session,
    String data,
    String name,
  ) async {
    expect(data, silence());
    loads++;
    playerToken = session;
    playing = true;
    return playbackStatus(session);
  }

  @override
  Future<VoicePlaybackStatus> playbackStatus(String session) async => (
    loaded: playerToken == session,
    playing: playerToken == session && playing,
    positionMs: position,
    durationMs: 1200,
  );
  @override
  Future<VoicePlaybackStatus> setPlaying(String session, bool value) async {
    if (playerToken == session) playing = value;
    return playbackStatus(session);
  }

  @override
  Future<VoicePlaybackStatus> seek(String session, int positionMs) async {
    if (playerToken == session) position = positionMs;
    return playbackStatus(session);
  }

  @override
  Future<void> releasePlayback(String session) async {
    releases++;
    if (playerToken == session) {
      playerToken = null;
      playing = false;
    }
  }
}

Finder key(String name) => find.byKey(ValueKey(name));
Future<void> tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

String ru(String en, String ru) => ru;

void main() {
  testWidgets('Edition-specific recording action inserts edited text after audio, preserving undo', (tester) async {
    final lib = Library()..autoCorrect = false..language = 'ru';
    addTearDown(lib.dispose);
    final original = {'id': 'voice', 'type': 'file', 'name': 'voice.m4a',
      'mime': 'audio/mp4', 'data': silence(), 'voiceDurationMs': 1200};
    final note = Note(id: 'voice-asr-action', title: 'Пример', blocks: [
      {'id': 'before', 'type': 'text', 'text': 'До', 'marks': <dynamic>[]},
      original,
      {'id': 'after', 'type': 'text', 'text': 'После', 'marks': <dynamic>[]},
    ]);
    final baseline = jsonEncode(note.blocks);
    final fake = FakeVoice();
    addTearDown(() => openTranscription = null);
    Future<void> mount() => tester.pumpWidget(MaterialApp(
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {},
        voiceAudioBackend: fake)),
    ));
    await mount();
    await tap(tester, key('voice-attachment-actions'));
    expect(find.text('Расшифровать'), findsNothing);
    Navigator.of(tester.element(find.text('Открыть файл'))).pop();
    await tester.pumpAndSettle();
    // Voice entry point registers the generic callback. Cancel leaves original
    // audio and document byte-for-byte unchanged.
    String? preview;
    openTranscription = (context, loadAudio, allowed, translate) async {
      expect(allowed(), isTrue);
      expect(await loadAudio(), silence());
      return preview;
    };
    await tester.pumpWidget(const SizedBox.shrink());
    await mount();
    await tester.pumpAndSettle();
    await tap(tester, key('voice-attachment-actions'));
    await tap(tester, find.text('Расшифровать'));
    expect(jsonEncode(note.blocks), baseline);
    preview = 'Исправленная расшифровка';
    await tap(tester, key('voice-attachment-actions'));
    await tap(tester, find.text('Расшифровать'));
    expect(note.blocks.length, 4);
    expect(note.blocks[1], original);
    expect(note.blocks[2]['text'], preview);
    expect(note.blocks[3]['text'], 'После');
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    editor.undo();
    await tester.pumpAndSettle();
    expect(jsonEncode(note.blocks), baseline);
    editor.redo();
    await tester.pumpAndSettle();
    expect(note.blocks[1]['data'], silence());
    expect(note.blocks[2]['text'], preview);
  });


  testWidgets(
    'No mic access before explicit record; denial and cancel leave note untouched',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      final note = Note(id: 'voice-denied', title: 'Example');
      final fake = FakeVoice()..deny = true;
      final baseline = jsonEncode(note.blocks);
      addTearDown(lib.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NoteEditor(
              note: note,
              lib: lib,
              changed: () {},
              voiceAudioBackend: fake,
            ),
          ),
        ),
      );
      expect(fake.starts, 0);
      await tap(tester, key('focus-attach'));
      await tap(tester, key('focus-voice-note'));
      expect(fake.starts, 0);
      await tap(tester, key('voice-start'));
      expect(fake.starts, 1);
      expect(key('voice-error'), findsOneWidget);
      await tap(tester, key('voice-cancel'));
      expect(jsonEncode(note.blocks), baseline);
      expect(fake.recording, false);
    },
  );

  for (final dark in [false, true]) {
    testWidgets('Compact voice recording and player at 320px 2x, dark=$dark', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final lib = Library()
        ..autoCorrect = false
        ..language = 'ru';
      final note = Note(
        id: 'voice-save',
        title: 'Пример',
        blocks: [
          {'id': 'line', 'type': 'text', 'text': 'Начало'},
        ],
      );
      final fake = FakeVoice();
      addTearDown(lib.dispose);
      final theme = ThemeData(
        platform: TargetPlatform.android,
        brightness: dark ? Brightness.dark : Brightness.light,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: NoteEditor(
              note: note,
              lib: lib,
              changed: () {},
              voiceAudioBackend: fake,
            ),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.focus('line').requestFocus();
      await tester.pumpAndSettle();
      await tap(tester, key('focus-attach'));
      await tap(tester, key('focus-voice-note'));
      expect(fake.starts, 0);
      expect(find.text('Голосовая заметка'), findsNothing);
      expect(find.text('Запишите звук прямо в эту заметку.'), findsNothing);
      expect(
        tester.getSize(key('voice-recorder-controls')).height,
        lessThanOrEqualTo(54),
      );
      expect(
        tester.getSize(key('voice-start')).height,
        greaterThanOrEqualTo(40),
      );
      expect(find.byTooltip('Записать'), findsOneWidget);
      await tap(tester, key('voice-start'));
      expect(fake.recording, true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(key('voice-capture-time'), findsOneWidget);
      await tap(tester, key('voice-save'));
      final block = note.blocks.singleWhere((b) => b['type'] == 'file');
      expect(block['name'], endsWith('.m4a'));
      expect(block['data'], silence());
      expect(block['voiceDurationMs'], 1200);
      expect(note.blocks.first['text'], 'Начало');
      expect(fake.recording, false);
      expect(fake.finishes, 1);
      expect(fake.loads, 0);
      expect(find.byType(VoiceAttachmentPlayer), findsOneWidget);
      expect(find.text(block['name'] as String), findsNothing);
      expect(
        tester.getSize(key('voice-player-card')).height,
        lessThanOrEqualTo(88),
      );
      expect(tester.getSize(key('voice-seek')).width, greaterThanOrEqualTo(64));
      await tap(tester, key('voice-play'));
      expect(fake.loads, 1);
      expect(fake.playing, true);
      await tap(tester, key('voice-play'));
      expect(fake.playing, false);
      final slider = tester.widget<Slider>(key('voice-seek'));
      slider.onChanged!(900);
      slider.onChangeEnd!(900);
      await tester.pumpAndSettle();
      expect(fake.position, 900);
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.any((b) => b['type'] == 'file'), false);
      expect(fake.releases, greaterThan(0));
      editor.redo();
      await tester.pumpAndSettle();
      expect(
        note.blocks.singleWhere((b) => b['type'] == 'file')['data'],
        silence(),
      );
      // Scroll/layout did not request mic or create another playback.
      expect(fake.starts, 1);
      expect(fake.loads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, scale) in [(400.0, 2.0), (1280.0, 2.0), (320.0, 1.0)]) {
    testWidgets(
      'Compact player hides file name but preserves a11y/actions at Windows $width / $scale',
      (tester) async {
        tester.view.physicalSize = Size(width, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final semantics = tester.ensureSemantics();
        final fake = FakeVoice();
        const name =
            'Голосовая заметка 27.12.2026 13-31-00 с длинным именем.m4a';
        var saved = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Column(
                children: [
                  VoiceAttachmentPlayer(
                    backend: fake,
                    name: name,
                    loadData: () async => silence(),
                    translate: ru,
                    isAllowed: () => true,
                    durationMs: 1200000,
                    onOpen: () async {},
                    onSave: () async {
                      saved = true;
                    },
                    onDelete: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.text(name), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('Аудиовложение: $name')),
          findsOneWidget,
        );
        expect(find.byTooltip('Воспроизвести'), findsOneWidget);
        expect(key('voice-play-time'), findsOneWidget);
        final card = tester.getSize(key('voice-player-card'));
        expect(card.height, lessThanOrEqualTo(width >= 1280 ? 52 : 88));
        expect(
          tester.getSize(key('voice-seek')).width,
          greaterThanOrEqualTo(64),
        );
        await tap(tester, key('voice-attachment-actions'));
        await tap(tester, find.text('Скачать в Загрузки'));
        expect(saved, true);
        await tap(tester, key('voice-play'));
        expect(fake.playing, true);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(fake.releases, greaterThan(0));
        expect(tester.takeException(), isNull);
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'Interrupted capture is explicitly saved, not auto-inserted; cancellation releases it',
    (tester) async {
      final fake = FakeVoice();
      VoiceClip? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showDialog<VoiceClip>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => VoiceRecorderDialog(
                      backend: fake,
                      translate: ru,
                      isAllowed: () => true,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tap(tester, find.text('Open'));
      await tap(tester, key('voice-start'));
      fake.recording = false;
      fake.ready = true;
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(fake.finishes, 0);
      expect(key('voice-save'), findsOneWidget);
      await tap(tester, key('voice-cancel'));
      expect(result, isNull);
      expect(fake.ready, false);
    },
  );

  test(
    'Ordinary audio attachment persists bytes and metadata through standard storage and portable sync',
    () async {
      final dir = await Directory.systemTemp.createTemp('mango-voice-');
      try {
        final store = AttachmentStore(dir.path);
        final meta = await store.saveBase64(
          noteId: 'voice-storage',
          name: 'voice.wav',
          base64Data: silence(),
        );
        final note = Note(
          id: 'voice-storage',
          folder: 'notes',
          title: 'Recording',
          blocks: [
            {
              'id': 'audio',
              'type': 'file',
              'name': 'voice.wav',
              'voiceDurationMs': 100,
              'attachmentId': meta.id,
              'relPath': meta.relPath,
              'sha256': meta.sha256Hex,
              'mime': meta.mime,
              'size': meta.sizeBytes,
            },
          ],
        );
        // Reopening the binary store and round-tripping note JSON retains the
        // same bytes, duration and standard content hash on all providers.
        final loaded = Note.from(jsonDecode(jsonEncode(note.json())));
        final block = loaded.blocks.single;
        expect(block['data'], isNull);
        expect(block['mime'], 'audio/wav');
        expect(block['voiceDurationMs'], 100);
        final reopened = AttachmentStore(dir.path);
        expect(
          await reopened.readBase64(block['relPath'] as String),
          silence(),
        );
        final portable = dav.portableNote(loaded.json());
        final pb = (portable['blocks'] as List).single as Map;
        expect(pb['voiceDurationMs'], 100);
        expect(pb['sha256'], meta.sha256Hex);
        expect(pb['relPath'], isNull);
        final backup = loaded.json();
        (backup['blocks'] as List).single['data'] = silence();
        final parsed = NotesBackup.parse({
          'format': 'folio',
          'version': 1,
          'notes': [backup],
          'folders': [],
        });
        expect(parsed.preview(const []), hasLength(1));
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
