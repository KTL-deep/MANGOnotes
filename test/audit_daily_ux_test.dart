import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/link_dialog.dart';
import 'package:folio/ui/quick_note_window.dart';

class _Library extends Library {
  final quick = Note(id: 'quick');
  final saved = <Map<String, dynamic>>[];

  @override
  Note openOrCreateQuickNote({bool forceNew = false}) {
    if (!notes.contains(quick)) notes.add(quick);
    return quick;
  }

  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> flush() async {
    saved.add(jsonDecode(jsonEncode(quick.content())) as Map<String, dynamic>);
  }
}

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'exact note links by keyboard but ambiguous matches do not ($platform)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = platform == TargetPlatform.android
            ? const Size(390, 844)
            : const Size(1000, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = _Library()
          ..folders.addAll([
            Folder(id: 'personal', name: 'Личные'),
            Folder(id: 'work', name: 'Работа'),
          ])
          ..notes.addAll([
            Note(id: 'contains', title: 'План проектирования'),
            Note(id: 'prefix', title: 'Проект здания'),
            Note(id: 'one', title: 'Проект', folder: 'work'),
            Note(
              id: 'body',
              title: 'Содержание',
              blocks: [
                {'id': 'block', 'type': 'text', 'text': 'Здесь проект'},
              ],
            ),
          ]);
        addTearDown(lib.dispose);
        LinkDialogResult? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showLinkDialog(
                      context: context,
                      lib: lib,
                      currentNoteId: 'host',
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        final search = find.byKey(const ValueKey('link-note-search'));
        Finder item(String id) => find.byKey(ValueKey('link-target-$id'));
        Future<void> open() async {
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Note / Section'));
          await tester.pumpAndSettle();
          await tester.enterText(search, 'пРоЕкТ');
          await tester.pumpAndSettle();
        }

        await open();
        expect(
          tester.getTopLeft(item('one')).dy,
          lessThan(tester.getTopLeft(item('prefix')).dy),
        );
        expect(
          tester.getTopLeft(item('prefix')).dy,
          lessThan(tester.getTopLeft(item('contains')).dy),
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(result?.noteId, 'one');
        expect(result?.newNoteTitle, isNull);

        result = null;
        lib.notes.add(Note(id: 'two', title: 'проект', folder: 'personal'));
        await open();
        expect(
          find.descendant(of: item('one'), matching: find.text('Работа')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: item('two'), matching: find.text('Личные')),
          findsOneWidget,
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(result, isNull);
        expect(search, findsOneWidget);
        await tester.tap(item('two'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('link-save-btn')));
        await tester.pumpAndSettle();
        expect(result?.noteId, 'two');
        expect(result?.newNoteTitle, isNull);
      },
    );
  }

  for (final lateEdit in ['untouched', 'renamed', 'removed', 'disposed']) {
    testWidgets(
      'Quick Note persists URI and quote before preview ($lateEdit)',
      (tester) async {
        final lib = _Library();
        addTearDown(lib.dispose);
        final completion = Completer<Map<String, dynamic>>();
        final capture = Uri(
          scheme: 'folio',
          host: 'quick-note',
          queryParameters: {
            'url': 'https://example.test/a',
            'text': 'A quoted line',
          },
        );
        await tester.pumpWidget(
          QuickNoteApp(
            lib: lib,
            initialUri: capture.toString(),
            fetchPreview: (_) {
              final blocks = lib.saved.single['blocks'] as List;
              expect(
                blocks.any((block) => block['url'] == 'https://example.test/a'),
                isTrue,
              );
              expect(
                blocks.any(
                  (block) =>
                      block['text'] == 'A quoted line' &&
                      block['quote'] == true,
                ),
                isTrue,
              );
              return completion.future;
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(lib.saved, hasLength(1));
        final card = lib.quick.blocks.singleWhere(
          (block) => block['type'] == 'link',
        );
        if (lateEdit == 'renamed') {
          card['title'] = 'Manual edit';
        } else if (lateEdit == 'removed') {
          lib.quick.blocks.remove(card);
        } else if (lateEdit == 'disposed') {
          await tester.pumpWidget(const SizedBox());
        }
        completion.complete({
          'title': 'Remote title',
          'description': 'Remote description',
        });
        await tester.pumpAndSettle();

        expect(
          card['title'],
          lateEdit == 'untouched'
              ? 'Remote title'
              : lateEdit == 'renamed'
              ? 'Manual edit'
              : 'example.test',
        );
        expect(lib.quick.blocks.contains(card), lateEdit != 'removed');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
