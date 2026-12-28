import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/ui/icons.dart';
import 'package:folio/ui/pdf_preview.dart';
import 'package:folio/ui/voice_note.dart';
import 'package:folio/ui/theme.dart';

import 'focus_editor_test.dart' show openEditor;
import 'voice_note_test.dart' show FakeVoice, silence;

// Synthetic 96x96 opaque grey PNG, so image menu has a real hit region.
const image =
    'iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAIAAABt+uBvAAABLUlEQVR4nO3OMQEAAAiAMKLaP4UNfOFwCca8E3agDjtQhx2oww7UYQfqsAN12IE67EAddqAOO1CHHajDDtRhB+qwA3XYgTrsQB12oA47UIcdqMMO1GEH6rADddiBOuxAHXagDjtQhx2oww7UYQfqsAN12IE67EAddqAOO1CHHajDDtRhB+qwA3XYgTrsQB12oA47UIcdqMMO1GEH6rADddiBOuxAHXagDjtQhx2oww7UYQfqsAN12IE67EAddqAOO1CHHajDDtRhB+qwA3XYgTrsQB12oA47UIcdqMMO1GEH6rADddiBOuxAHXagDjtQhx2oww7UYQfqsAN12IE67EAddqAOO1CHHajDDtRhB+qwA3XYgTrsQB12oA47UIcdqMMO1GEH6rADddiBugUK14JZasSE1QAAAABJRU5ErkJggg==';

Finder key(String name) => find.byKey(ValueKey(name));
void expectHorizontal(Finder control) {
  expect(control, findsOneWidget);
  expect(
    find.descendant(of: control, matching: find.byIcon(AppIcons.more)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: control, matching: find.byIcon(Icons.more_vert)),
    findsNothing,
  );
  expect(
    find.descendant(
      of: control,
      matching: find.byIcon(Icons.more_vert_rounded),
    ),
    findsNothing,
  );
  expect(AppIcons.more, Icons.more_horiz_rounded);
}

void main() {
  for (final phone in [true, false]) {
    final platform = phone ? TargetPlatform.android : TargetPlatform.windows;
    final size = phone ? const Size(390, 844) : const Size(1280, 800);
    testWidgets(
      'Real folder/workspace menu is horizontal and still opens ($platform)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = Library();
        addTearDown(lib.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: FolioTheme.build(
              dark: false,
              accentId: lib.accent,
            ).copyWith(platform: platform),
            home: app.Home(lib: lib),
          ),
        );
        await tester.pumpAndSettle();
        final menu = key(phone ? 'folders-more-menu' : 'workspace-more-menu');
        expectHorizontal(menu);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'Real image menu horizontal icon keeps size, tooltip and actions ($platform)',
      (tester) async {
        final note = Note(
          id: 'image-note',
          blocks: [
            {
              'id': 'img',
              'type': 'file',
              'name': 'synthetic.png',
              'data': image,
            },
            {'id': 'tail', 'type': 'text', 'text': '', 'marks': <dynamic>[]},
          ],
        );
        await openEditor(tester, note, size: size, platform: platform);
        // Allow the codec to resolve the real preview before checking its hit area.
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();
        final control = key('img-menu-img');
        expectHorizontal(control);
        final button = tester.widget<PopupMenuButton<String>>(control);
        expect(button.tooltip, 'Действия с изображением');
        expect((button.icon! as Icon).size, 18);
        expect(button.constraints!.minHeight, 30);
        expect(button.constraints!.minWidth, 30);
        await tester.tap(control);
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenuItem<String>), findsNWidgets(3));
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'PDF and recording actions are horizontal, remain functional ($platform)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        int opened = 0;
        int pdfReads = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: Column(
                children: [
                  PdfAttachmentPreview(
                    name: 'file.pdf',
                    loadData: () async {
                      pdfReads++;
                      return '';
                    },
                    translate: (en, ru) => en,
                  ),
                  VoiceAttachmentPlayer(
                    backend: FakeVoice(),
                    name: 'test.m4a',
                    loadData: () async => silence(),
                    translate: (en, ru) => en,
                    isAllowed: () => true,
                    durationMs: 1200,
                    onOpen: () async {
                      opened++;
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pdf = find.byWidgetPredicate(
          (w) => w is PopupMenuButton<PdfDisplaySize>,
        );
        expectHorizontal(pdf);
        final voice = key('voice-attachment-actions');
        expectHorizontal(voice);
        expect(
          tester.widget<PopupMenuButton<String>>(voice).tooltip,
          'Recording actions',
        );
        await tester.tap(voice);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open file'));
        await tester.pumpAndSettle();
        expect(opened, 1);
        await tester.tap(pdf);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Medium'));
        await tester.pumpAndSettle();
        expect(pdfReads, 1);
        expect(find.textContaining('Cannot preview this PDF'), findsOneWidget);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }
}
