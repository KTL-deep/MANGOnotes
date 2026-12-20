import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _QuoteLibrary extends Library {
  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {}
}

Map<String, dynamic> _quote(
  String text, {
  List<Map<String, dynamic>> marks = const [],
}) => <String, dynamic>{
  'id': 'quote-fixture',
  'type': 'text',
  'text': text,
  'quote': true,
  'marks': marks,
};

Future<NoteEditorState> openQuote(
  WidgetTester tester,
  Note note, {
  bool phone = false,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final lib = _QuoteLibrary()..notes.add(note);
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  if (phone) {
    await tester.tap(find.text('All Notes').first);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text(note.title).first);
  await tester.pumpAndSettle();
  final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
  editor.focus(note.blocks.first['id'] as String).requestFocus();
  await tester.pumpAndSettle();
  return editor;
}

Future<void> enter(WidgetTester tester, {bool soft = false}) async {
  if (soft) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  if (soft) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    testWidgets(
      'Hardware quote exits only after three ordinary Enters (phone: $phone)',
      (tester) async {
        final note = Note(
          id: 'quote-hardware',
          title: 'Quote fixture',
          blocks: [
            _quote(
              'Text',
              marks: [
                {'a': 0, 'b': 4, 's': 'bold'},
              ],
            ),
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final original = editor.controller(note.blocks.first);
        original.selection = const TextSelection.collapsed(offset: 4);

        for (var i = 0; i < 6; i++) {
          await enter(tester, soft: true);
          expect(note.blocks.single['quote'], isTrue);
        }
        final softText = 'Text${'\n' * 6}';
        expect(original.text, softText);

        await enter(tester);
        expect(note.blocks.single['quote'], isTrue);
        expect(original.text, '$softText\n');
        await enter(tester);
        expect(note.blocks.single['quote'], isTrue);
        expect(original.text, '$softText\n\n');
        await enter(tester);
        expect(note.blocks.length, 2);
        expect(note.blocks.first['text'], softText);
        // The soft line breaks inherit the current style, like ordinary
        // typed characters; none of the original text loses its mark.
        expect(note.blocks.first['marks'], [
          {'a': 0, 'b': softText.length, 's': 'bold'},
        ]);
        expect(note.blocks.last['quote'], isNull);
        expect(note.blocks.last['text'], '');
        expect(editor.focus(note.blocks.last['id'] as String).hasFocus, isTrue);

        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.single['quote'], isTrue);
        expect(note.blocks.single['text'], '$softText\n\n');
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }

  testWidgets(
    'Quote Shift+Enter replaces a selection and preserves formatting across exit',
    (tester) async {
      final note = Note(
        id: 'quote-selection',
        title: 'Mid quote fixture',
        blocks: [
          _quote(
            'leftXYZ\nright',
            marks: [
              {'a': 0, 'b': 4, 's': 'bold'},
              {'a': 8, 'b': 13, 's': 'italic'},
            ],
          ),
        ],
      );
      final editor = await openQuote(tester, note);
      final quote = editor.controller(note.blocks.first);
      quote.selection = const TextSelection(baseOffset: 4, extentOffset: 7);
      await enter(tester, soft: true);
      expect(quote.text, 'left\n\nright');
      expect(quote.selection.baseOffset, 5);
      await enter(tester);
      expect(note.blocks.single['text'], 'left\n\n\nright');
      await enter(tester);
      expect(note.blocks.single['text'], 'left\n\n\n\nright');
      await enter(tester);
      expect(note.blocks.map((b) => b['text']), ['left\n', 'right']);
      expect(note.blocks.first['marks'], [
        {'a': 0, 'b': 4, 's': 'bold'},
      ]);
      expect(note.blocks.last['marks'], [
        {'a': 0, 'b': 5, 's': 'italic'},
      ]);
      expect(note.blocks.last['quote'], isNull);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Typing interrupts the quote exit gesture and the split keeps suffix text',
    (tester) async {
      final note = Note(
        id: 'quote-interrupted',
        title: 'Interrupted fixture',
        blocks: [_quote('leftRight')],
      );
      final editor = await openQuote(tester, note);
      final quote = editor.controller(note.blocks.first);
      quote.selection = const TextSelection.collapsed(offset: 4);
      await enter(tester);
      await enter(tester);
      expect(quote.text, 'left\n\nRight');
      quote.value = const TextEditingValue(
        text: 'left\n\nnewRight',
        selection: TextSelection.collapsed(offset: 9),
      );
      await enter(tester);
      await enter(tester);
      expect(note.blocks.single['quote'], isTrue);
      await enter(tester);
      expect(note.blocks.map((b) => b['text']), ['left\n\nnew', 'Right']);
      expect(note.blocks.last['quote'], isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android IME keeps two Enters in an empty quote and exits on the third',
    (tester) async {
      final note = Note(
        id: 'quote-ime',
        title: 'IME quote fixture',
        blocks: [_quote('')],
      );
      final editor = await openQuote(tester, note, phone: true);
      final quote = editor.controller(note.blocks.first);
      quote.selection = const TextSelection.collapsed(offset: 0);
      Future<void> input(
        String text, {
        TextRange composing = TextRange.empty,
      }) async {
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
            composing: composing,
          ),
        );
        await tester.pumpAndSettle();
      }

      await input('\n');
      expect(note.blocks.single['quote'], isTrue);
      expect(note.blocks.single['text'], '\n');
      await input('\n\n');
      expect(note.blocks.single['quote'], isTrue);
      expect(note.blocks.single['text'], '\n\n');
      await input('\n\n\n');
      expect(note.blocks.single['quote'], isNull);
      expect(note.blocks.single['text'], '');

      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.single['quote'], isTrue);
      editor.focus('quote-fixture').requestFocus();
      await tester.pumpAndSettle();
      await input('かな', composing: const TextRange(start: 0, end: 2));
      expect(
        editor.controller(note.blocks.single).value.composing,
        const TextRange(start: 0, end: 2),
      );
      expect(note.blocks.single['quote'], isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
