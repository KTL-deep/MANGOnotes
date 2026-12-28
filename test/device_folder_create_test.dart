import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/data/smart_folder_rules.dart';

class _Library extends Library {
  final saved = <Folder>[];
  _Library() {
    language = 'en';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.add(Folder(id: 'work', name: 'Existing folder'));
    notes.add(
      Note(id: 'sample', folder: 'work', title: 'Synthetic', tags: '#example'),
    );
  }
  @override
  Future<void> folderSave(Folder folder) async {
    saved.add(folder);
    notifyListeners();
  }

  @override
  Future<void> preference(String key, String value) async {}
}

Finder _k(String name) => find.byKey(ValueKey(name));

void main() {
  for (final (width, platform) in [
    (320.0, TargetPlatform.android),
    (1280.0, TargetPlatform.windows),
  ]) {
    testWidgets(
      'One root plus creates ordinary and smart folders without duplicated controls $platform',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = _Library();
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        final plus = _k('root-folder-create');
        expect(find.text('On My Device'), findsOneWidget);
        expect(find.byTooltip('Create folder'), findsNothing);
        expect(plus, findsOneWidget);
        expect(
          tester.getSize(plus).width,
          platform == TargetPlatform.android ? 44 : 32,
        );
        await tester.tap(plus);
        await tester.pumpAndSettle();
        expect(_k('root-folder-create-ordinary'), findsOneWidget);
        expect(_k('root-folder-create-smart'), findsOneWidget);
        await tester.tap(_k('root-folder-create-ordinary'));
        await tester.pumpAndSettle();
        final ordinaryDialog = _k('new-folder-dialog');
        expect(ordinaryDialog, findsOneWidget);
        expect(_k('new-folder-make-smart'), findsNothing);
        expect(_k('smart-folder-dialog'), findsNothing);
        final field = find.descendant(
          of: ordinaryDialog,
          matching: find.byType(TextField),
        );
        await tester.enterText(field, 'Ordinary fixture');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(lib.saved, hasLength(1));
        expect(lib.saved.single.name, 'Ordinary fixture');
        expect(lib.saved.single.rule, isNull);
        expect(lib.saved.single.parent, isNull);
        if (platform == TargetPlatform.android) {
          await tester.tap(_k('back-to-folders'));
          await tester.pumpAndSettle();
        }
        await tester.tap(plus);
        await tester.pumpAndSettle();
        await tester.tap(_k('root-folder-create-smart'));
        await tester.pumpAndSettle();
        expect(ordinaryDialog, findsNothing);
        expect(_k('smart-folder-dialog'), findsOneWidget);
        await tester.enterText(_k('smart-folder-name'), 'Smart fixture');
        await tester.pumpAndSettle();
        await tester.tap(_k('sf-save'));
        await tester.pumpAndSettle();
        expect(lib.saved, hasLength(2));
        final smart = lib.saved.last;
        expect(smart.name, 'Smart fixture');
        expect(smart.parent, isNull);
        expect(
          SmartFolderRule.parse(smart.rule).conditions.single.value,
          '#example',
        );
        expect(lib.notes.single.folder, 'work');
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
