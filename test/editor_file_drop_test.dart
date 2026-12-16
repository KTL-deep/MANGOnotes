import 'dart:convert';

import 'package:folio/editor.dart';
import 'package:folio/editor/file_drop_target.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _DropLibrary extends Library {
  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {}
}

Map<String, dynamic> _line(String id, String text) => {
  'id': id,
  'type': 'text',
  'text': text,
  'marks': <dynamic>[],
};

void main() {
  testWidgets(
    'Folio file drop is one undoable batch and remains scoped to the current editor',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final first = Note(
        id: 'drop-first',
        title: 'Drop target one',
        blocks: [_line('drop-a', 'Start'), _line('drop-next', 'Next')],
      );
      final second = Note(
        id: 'drop-second',
        title: 'Drop target two',
        blocks: [_line('drop-b', 'Other note')],
      );
      final lib = _DropLibrary()..notes.addAll([first, second]);
      addTearDown(lib.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? armed;
      messenger.setMockDecodedMessageHandler(Native.channel, (raw) async {
        final j = jsonDecode(raw!) as Map<String, dynamic>;
        final args = j['args'] as Map<String, dynamic>;
        if (j['method'] == 'setFileDropTarget') {
          armed = args['token'] as String;
          expect(args['right'], greaterThan(args['left']));
          expect(args['bottom'], greaterThan(args['top']));
          return jsonEncode({'value': true});
        }
        if (j['method'] == 'clearFileDropTarget') {
          if (armed == args['token']) armed = null;
          return jsonEncode({'value': true});
        }
        if (j['method'] == 'pick') {
          return jsonEncode({
            'value': {'name': 'picker.txt', 'data': 'Yg=='},
          });
        }
        return jsonEncode({'value': null});
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(Native.channel, null),
      );

      final drop = NoteFileDropTarget.channel;
      Future<void> notify(Map<String, dynamic> event) async {
        await messenger.handlePlatformMessage(
          drop.name,
          drop.codec.encodeMessage(jsonEncode(event)),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      expect(armed, isNull);
      await tester.tap(find.text(first.title).first);
      await tester.pumpAndSettle();
      final initial = armed!;
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.focus('drop-a').requestFocus();
      await tester.pumpAndSettle();

      await notify({'event': 'hover', 'token': initial, 'over': true});
      final feedback = find.byKey(const ValueKey('note-file-drop-feedback'));
      expect(feedback, findsOneWidget);
      await notify({
        'event': 'drop',
        'token': initial,
        'files': [
          {'name': 'document.pdf', 'data': 'YQ=='},
          {'name': '../outside.txt', 'data': 'YQ=='},
          {
            'name': 'safe image.png',
            'data':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=',
          },
        ],
        'skipped': 0,
      });
      expect(feedback, findsNothing);
      expect(first.blocks.map((b) => b['type']), [
        'text',
        'file',
        'file',
        'text',
        'text',
      ]);
      expect(
        first.blocks.where((b) => b['type'] == 'file').map((b) => b['name']),
        ['document.pdf', 'safe image.png'],
      );
      expect(first.blocks.last['text'], 'Next');
      expect(editor.focus(first.blocks[3]['id'] as String).hasFocus, isTrue);
      expect(
        find.text('Files not attached: 1. Check file access and size.'),
        findsOneWidget,
      );
      editor.undo();
      await tester.pumpAndSettle();
      expect(first.blocks.map((b) => b['id']), ['drop-a', 'drop-next']);

      await notify({'event': 'hover', 'token': initial, 'over': true});
      expect(feedback, findsOneWidget);
      await tester.tap(find.text(second.title).first);
      await tester.pumpAndSettle();
      expect(armed, isNot(initial));
      expect(feedback, findsNothing);
      await notify({
        'event': 'drop',
        'token': initial,
        'files': [
          {'name': 'stale.txt', 'data': 'YQ=='},
        ],
      });
      expect(first.blocks, hasLength(2));
      expect(second.blocks, hasLength(1));

      final secondEditor = tester.state<NoteEditorState>(
        find.byType(NoteEditor),
      );
      await secondEditor.attach();
      await tester.pumpAndSettle();
      expect(
        second.blocks.where((b) => b['type'] == 'file').single['name'],
        'picker.txt',
      );

      final former = armed!;
      second.locked = true;
      lib.notifyListeners();
      await tester.pumpAndSettle();
      expect(armed, isNull);
      await notify({
        'event': 'drop',
        'token': former,
        'files': [
          {'name': 'protected.txt', 'data': 'YQ=='},
        ],
      });
      expect(second.blocks.where((b) => b['type'] == 'file'), hasLength(1));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
