import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind, SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:folio/ui/optional_transcription.dart';
import 'package:folio/ui/theme.dart';
import 'package:folio/ui/voice_note.dart';

import 'voice_note_test.dart' show FakeVoice, silence;

/// The real workspace UI, with strictly memory-only notes and a silence
/// fixture. No SQLite, clipboard, microphone, recognition model or network.
class _ComposeLibrary extends Library {
  _ComposeLibrary() {
    language = 'en';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.addAll([
      Folder(id: 'capture', name: 'Capture folder'),
      Folder(id: 'other', name: 'Other folder'),
    ]);
    notes.add(
      Note(id: 'existing', folder: 'capture', title: 'Existing fixture'),
    );
  }

  final List<({String folder, String data, int durationMs})> captures = [];
  final List<String> ordinary = [];
  final List<Note> voiceNotes = [];

  @override
  void changed(Note note) => notifyListeners();

  @override
  void markOpened(Note note) {
    lastOpenedNoteId = note.id;
    note.openedAt = DateTime.now().millisecondsSinceEpoch;
  }

  @override
  Future<void> preference(String key, String value) async {
    notifyListeners();
  }

  @override
  Future<void> lockAll() async {}

  @override
  Note create([String folder = 'notes', String? source]) {
    ordinary.add(folder);
    return super.create(folder, source);
  }

  @override
  Future<Note?> createVoiceNote(
    String folder,
    String data,
    int durationMs,
  ) async {
    captures.add((folder: folder, data: data, durationMs: durationMs));
    final note = Note(
      id: 'voice-fixture-${captures.length}',
      folder: folder,
      title: 'Voice fixture',
      blocks: [
        {
          'id': 'voice-file-${captures.length}',
          'type': 'file',
          'name': 'synthetic-silence.wav',
          'data': data,
          'voiceDurationMs': durationMs,
          'voiceCapture': true,
        },
        {
          'id': 'voice-text-${captures.length}',
          'type': 'text',
          'text': '',
          'marks': <dynamic>[],
        },
      ],
    );
    notes.add(note);
    voiceNotes.add(note);
    changed(note);
    return note;
  }
}

class _SignalVoice extends FakeVoice {
  @override
  double? get captureAmplitude => 0.32;
}

class _DeferredVoice extends FakeVoice {
  final startReply = Completer<bool>();

  @override
  Future<bool> startCapture(String session) async {
    starts++;
    final accepted = await startReply.future;
    if (accepted) {
      captureToken = session;
      recording = true;
    }
    return accepted;
  }
}

Finder _k(String name) => find.byKey(ValueKey(name));
final _android = TargetPlatformVariant.only(TargetPlatform.android);
final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

Future<_ComposeLibrary> _open(
  WidgetTester tester,
  VoiceAudioBackend backend, {
  bool desktop = false,
  OpenTranscription? automatic,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = desktop
      ? const Size(1280, 800)
      : const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = _ComposeLibrary();
  final priorRunner = openAutomaticTranscription;
  openAutomaticTranscription = automatic;
  addTearDown(() => openAutomaticTranscription = priorRunner);
  addTearDown(lib.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: FolioTheme.build(dark: false, accentId: lib.accent),
      home: app.Home(lib: lib, voiceCaptureBackend: backend),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Capture folder').hitTestable().first);
  await tester.pumpAndSettle();
  expect(
    _k(desktop ? 'notes-compose' : 'focus-compose-mobile'),
    findsOneWidget,
  );
  return lib;
}

Future<TestGesture> _hold(WidgetTester tester, {bool desktop = false}) async {
  final compose = _k(desktop ? 'notes-compose' : 'focus-compose-mobile');
  final gesture = await tester.startGesture(
    tester.getCenter(compose),
    kind: desktop ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
  );
  await tester.pump(const Duration(milliseconds: 550));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 180));
  return gesture;
}

Future<TestGesture> _lockHold(WidgetTester tester) async {
  final gesture = await _hold(tester);
  await gesture.moveBy(const Offset(0, -90));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 180));
  expect(_k('voice-compose-stop'), findsOneWidget);
  return gesture;
}

void _verifyOneCapture(_ComposeLibrary lib, FakeVoice voice) {
  expect(voice.starts, 1);
  expect(voice.finishes, 1);
  expect(voice.recording, false);
  expect(lib.ordinary, isEmpty);
  expect(lib.captures, [
    (folder: 'capture', data: silence(), durationMs: 1200),
  ]);
  expect(lib.voiceNotes, hasLength(1));
  expect(lib.voiceNotes.single.folder, 'capture');
  expect(lib.notes.where((n) => n.title == 'Voice fixture'), hasLength(1));
  final audio = lib.voiceNotes.single.blocks
      .where((b) => b['voiceCapture'] == true)
      .single;
  expect(audio['data'], silence());
  expect(audio['voiceDurationMs'], 1200);
}

Future<void> _deliverVoiceWidget(WidgetTester tester) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
    Native.channel.name,
    Native.channel.codec.encodeMessage(jsonEncode({
      'event': 'androidWidget', 'action': 'voice',
    })),
    (_) {},
  );
  await tester.pump();
}

void main() {
  for (final desktop in [false, true]) {
    testWidgets(
      'Compose exposes one native button label and action desktop=$desktop',
      (tester) async {
        final semantics = tester.ensureSemantics();

        final voice = FakeVoice();
        final lib = await _open(tester, voice, desktop: desktop);
        final nodeFinder = find.semantics.byLabel('New note');
        expect(nodeFinder.evaluate(), hasLength(1));
        final data = nodeFinder.evaluate().single.getSemanticsData();
        expect(data.flagsCollection.isButton, true);
        expect(data.hasAction(SemanticsAction.tap), true);
        tester.semantics.tap(nodeFinder);
        await tester.pumpAndSettle();
        expect(lib.ordinary, ['capture']);
        expect(voice.starts, 0);
        expect(lib.captures, isEmpty);
        semantics.dispose();
      },
      variant: desktop ? _windows : _android,
    );
  }

  testWidgets(
    'Accessible compose changes to exactly one Stop and save action',
    (tester) async {
      final semantics = tester.ensureSemantics();

      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump();
      expect(find.semantics.byLabel('New note').evaluate(), isEmpty);
      final stop = find.semantics.byLabel('Stop and save');
      expect(stop.evaluate(), hasLength(1));
      expect(
        stop.evaluate().single.getSemanticsData().hasAction(
          SemanticsAction.tap,
        ),
        true,
      );
      tester.semantics.tap(stop);
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
      semantics.dispose();
    },
    variant: _android,
  );

  testWidgets(
    'Warm Android widget event delivered before resumed opens foreground confirmation once',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      // Android onNewIntent can deliver the trusted widget event while Flutter
      // still reports paused, before subsequent resume callbacks are processed.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await _deliverVoiceWidget(tester);
      await _deliverVoiceWidget(tester); // duplicate must coalesce into one dialog
      expect(_k('voice-recorder-dialog'), findsNothing);
      expect(voice.starts, 0);
      expect(lib.captures, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_k('voice-recorder-dialog'), findsOneWidget);
      expect(_k('voice-start'), findsOneWidget);
      expect(voice.starts, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_k('voice-recorder-dialog'), findsNothing);
      expect(lib.notes, hasLength(1));
    },
    variant: _android,
  );

  testWidgets(
    'Expired warm widget request never opens later without fresh user action',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _deliverVoiceWidget(tester);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_k('voice-recorder-dialog'), findsNothing);
      expect(voice.starts, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      // A fresh user request while foregrounded still works normally.
      await _deliverVoiceWidget(tester);
      await tester.pumpAndSettle();
      expect(_k('voice-recorder-dialog'), findsOneWidget);
      await tester.tap(_k('voice-cancel'));
      await tester.pumpAndSettle();
      expect(lib.notes, hasLength(1));
    },
    variant: _android,
  );

  testWidgets(
    'Pending warm widget request is rejected if the selected note becomes protected',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _deliverVoiceWidget(tester);
      final dynamic home = tester.state(find.byType(app.Home));
      lib.notes.single.locked = true;
      home.selected = lib.notes.single;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_k('voice-recorder-dialog'), findsNothing);
      expect(voice.starts, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
    },
    variant: _android,
  );

  testWidgets(
    'Real mobile FAB short tap creates an ordinary note in the selected folder',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      await tester.tap(_k('focus-compose-mobile'));
      await tester.pumpAndSettle();
      expect(lib.ordinary, ['capture']);
      expect(lib.captures, isEmpty);
      expect(voice.starts, 0);
      expect(find.byType(NoteEditor), findsOneWidget);
      expect(
        tester.widget<NoteEditor>(find.byType(NoteEditor)).note.folder,
        'capture',
      );
    },
    variant: _android,
  );

  testWidgets(
    'Real mobile FAB hold shows only the waveform and release saves exactly one voice note',
    (tester) async {
      final voice = _SignalVoice();
      final lib = await _open(tester, voice);
      final gesture = await _hold(tester);
      expect(voice.starts, 1);
      expect(voice.recording, isTrue);
      expect(lib.captures, isEmpty);
      expect(_k('voice-compose-mic'), findsOneWidget);
      expect(_k('voice-capture-panel'), findsOneWidget);
      expect(_k('voice-signal-wave'), findsOneWidget);
      final panel = _k('voice-capture-panel');
      expect(
        find.descendant(of: panel, matching: find.byType(Text)),
        findsNothing,
      );
      expect(
        find.descendant(of: panel, matching: find.byType(IconButton)),
        findsNothing,
      );
      expect(
        find.descendant(of: panel, matching: find.byType(Material)),
        findsNothing,
      );
      expect(
        tester.getRect(_k('voice-signal-wave')).right,
        lessThanOrEqualTo(tester.getRect(_k('focus-compose-mobile')).left),
      );
      expect(_k('voice-hold-time'), findsNothing);
      expect(_k('voice-hold-cancel'), findsNothing);
      expect(_k('voice-hold-stop'), findsNothing);
      expect(_k('voice-compose-stop'), findsNothing);
      expect(
        tester.widget<AnimatedOpacity>(_k('voice-recording-scrim')).opacity,
        1,
      );
      final scrim = tester.widget<ColoredBox>(
        find.descendant(
          of: _k('voice-recording-scrim'),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(scrim.color, Colors.black.withValues(alpha: .75));
      await gesture.up();
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
      expect(_k('voice-capture-panel'), findsNothing);
      expect(
        tester.widget<NoteEditor>(find.byType(NoteEditor)).note,
        same(lib.voiceNotes.single),
      );
      expect(tester.takeException(), isNull);
    },
    variant: _android,
  );

  testWidgets(
    'Upward swipe locks the hold; release does not save until explicit Stop',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 250));
      expect(voice.recording, isTrue);
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(_k('voice-compose-stop'), findsOneWidget);
      await tester.tap(_k('focus-compose-mobile'));
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
      expect(find.byType(NoteEditor), findsOneWidget);
    },
    variant: _android,
  );

  testWidgets(
    'System Back cancels locked capture without creating a note',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump();
      expect(_k('voice-hold-cancel'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(voice.recording, false);
      expect(voice.cancels, greaterThanOrEqualTo(1));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      expect(_k('voice-capture-panel'), findsNothing);
      expect(_k('focus-compose-mobile'), findsOneWidget);
    },
    variant: _android,
  );

  testWidgets(
    'Horizontal swipe left cancels the recording before locking without creating a note',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _hold(tester);
      expect(voice.recording, isTrue);
      expect(_k('voice-compose-mic'), findsOneWidget);
      await gesture.moveBy(const Offset(-90, -8));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(voice.recording, false);
      expect(_k('voice-capture-panel'), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(voice.cancels, greaterThanOrEqualTo(1));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      expect(_k('focus-compose-mobile'), findsOneWidget);
    },
    variant: _android,
  );

  testWidgets(
    'Release during async microphone consent cancels late successful start',
    (tester) async {
      final voice = _DeferredVoice();
      final lib = await _open(tester, voice);
      final gesture = await _hold(tester);
      expect(voice.starts, 1);
      expect(voice.recording, false);
      expect(_k('voice-hold-time'), findsNothing);
      expect(
        tester.widget<AnimatedOpacity>(_k('voice-recording-scrim')).opacity,
        0,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      voice.startReply.complete(true);
      await tester.pumpAndSettle();
      expect(voice.recording, false);
      expect(voice.cancels, greaterThanOrEqualTo(2));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      expect(_k('voice-capture-panel'), findsNothing);
    },
    variant: _android,
  );

  testWidgets(
    'Moving before long-press threshold cancels without a note or permission request',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await tester.startGesture(
        tester.getCenter(_k('focus-compose-mobile')),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await gesture.moveBy(const Offset(0, -90));
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(voice.starts, 0);
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
    },
    variant: _android,
  );

  testWidgets(
    'App background cancels a locked recording and does not persist',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(voice.recording, false);
      expect(voice.cancels, greaterThanOrEqualTo(1));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_k('voice-capture-panel'), findsNothing);
    },
    variant: _android,
  );

  testWidgets(
    'Locked hold keeps the initial destination even if a different folder is opened',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump();
      // Modal recording scrim deliberately blocks ordinary list taps. A
      // programmatic route change must still preserve the original destination.
      final dynamic home = tester.state(find.byType(app.Home));
      home.choose('other');
      await tester.pump();
      expect(voice.recording, isTrue);
      expect(lib.captures, isEmpty);
      await tester.tap(_k('focus-compose-mobile'));
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
    },
    variant: _android,
  );

  testWidgets(
    'Desktop compose click remains ordinary without microphone activation',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice, desktop: true);
      await tester.tap(_k('notes-compose'));
      await tester.pumpAndSettle();
      expect(lib.ordinary, ['capture']);
      expect(lib.captures, isEmpty);
      expect(voice.starts, 0);
      expect(find.byType(NoteEditor), findsOneWidget);
    },
    variant: _windows,
  );

  testWidgets(
    'Desktop mouse hold and release records exactly one voice note in the selected folder',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice, desktop: true);
      final gesture = await _hold(tester, desktop: true);
      expect(voice.starts, 1);
      expect(voice.recording, isTrue);
      expect(lib.ordinary, isEmpty);
      expect(_k('voice-hold-cancel'), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
      expect(_k('voice-capture-panel'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: _windows,
  );

  testWidgets(
    'Desktop mouse pointer cancellation discards recording without an ordinary note',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice, desktop: true);
      final gesture = await _hold(tester, desktop: true);
      expect(voice.recording, isTrue);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(voice.recording, false);
      expect(voice.cancels, greaterThanOrEqualTo(1));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      expect(_k('voice-capture-panel'), findsNothing);
    },
    variant: _windows,
  );

  testWidgets(
    'Locked recording stops and discards when another modal covers Home',
    (tester) async {
      final voice = FakeVoice();
      final lib = await _open(tester, voice);
      final gesture = await _lockHold(tester);
      await gesture.up();
      await tester.pump();
      final context = tester.element(find.byType(app.Home));
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('Synthetic modal')),
        ),
      );
      await tester.pump();
      // Native poll detects the lost foreground route within 250ms.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic modal'), findsOneWidget);
      expect(voice.recording, false);
      expect(voice.cancels, greaterThanOrEqualTo(1));
      expect(voice.finishes, 0);
      expect(lib.captures, isEmpty);
      expect(lib.ordinary, isEmpty);
      expect(lib.notes, hasLength(1));
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(_k('voice-capture-panel'), findsNothing);
    },
    variant: _android,
  );

  testWidgets(
    'New voice recording is committed before optional ASR; transcript inserted once before audio',
    (tester) async {
      final voice = FakeVoice();
      late _ComposeLibrary lib;
      int recognitionCalls = 0;
      lib = await _open(
        tester,
        voice,
        automatic: (_, loadAudio, allowed, translate) async {
          recognitionCalls++;
          expect(lib.voiceNotes, hasLength(1));
          expect(lib.notes, contains(same(lib.voiceNotes.single)));
          final audio = lib.voiceNotes.single.blocks.first;
          expect(audio['voiceCapture'], isTrue);
          expect(audio['voiceTranscriptBlockId'], isNull);
          expect(audio['data'], silence());
          expect(allowed(), isTrue);
          expect(await loadAudio(), silence());
          return '  Synthetic transcript\nSecond line  ';
        },
      );
      final gesture = await _hold(tester);
      await gesture.up();
      await tester.pumpAndSettle();
      _verifyOneCapture(lib, voice);
      expect(recognitionCalls, 1);
      final note = lib.voiceNotes.single;
      expect(note.blocks.first['text'], 'Synthetic transcript\nSecond line');
      final audio = note.blocks[1];
      expect(audio['voiceTranscriptBlockId'], note.blocks.first['id']);
      expect(audio['data'], silence());
      expect(
        lib.insertVoiceTranscript(note, audio['id'] as String, 'duplicate'),
        false,
      );
      expect(note.blocks.where((b) => b['text'] == 'duplicate'), isEmpty);
    },
    variant: _android,
  );

  testWidgets('Unavailable local ASR does not lose saved recording', (
    tester,
  ) async {
    final voice = FakeVoice();
    int calls = 0;
    final lib = await _open(
      tester,
      voice,
      automatic: (_, loadAudio, allowed, translate) async {
        calls++;
        expect(allowed(), isTrue);
        expect(await loadAudio(), silence());
        return null;
      },
    );
    final gesture = await _hold(tester);
    await gesture.up();
    await tester.pumpAndSettle();
    _verifyOneCapture(lib, voice);
    expect(calls, 1);
    expect(lib.voiceNotes.single.blocks.first['voiceCapture'], isTrue);
    expect(
      lib.voiceNotes.single.blocks.first['voiceTranscriptBlockId'],
      isNull,
    );
  }, variant: _android);
}
