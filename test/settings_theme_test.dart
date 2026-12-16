import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/library.dart';
import 'package:folio/main.dart';
import 'package:folio/ui/theme.dart';

class _ThemeLibrary extends Library {
  @override
  Future<void> preference(String key, String value) async {
    expect(key, 'theme');
    theme = value;
    notifyListeners();
  }
}

void main() {
  testWidgets('Open settings sheet follows light and dark themes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 850);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final lib = _ThemeLibrary();
    addTearDown(lib.dispose);
    final light = FolioTheme.build(dark: false, accentId: lib.accent);
    final dark = FolioTheme.build(dark: true, accentId: lib.accent);

    await tester.pumpWidget(
      ListenableBuilder(
        listenable: lib,
        builder: (_, _) => MaterialApp(
          theme: light,
          darkTheme: dark,
          themeMode: lib.theme == 'dark' ? ThemeMode.dark : ThemeMode.light,
          home: Home(lib: lib),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('folders-more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    final settings = find.byKey(const ValueKey('settings-dialog'));
    final sheet = find.ancestor(
      of: settings,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Material &&
            widget.borderRadius ==
                const BorderRadius.vertical(top: Radius.circular(28)),
      ),
    );

    expect(
      tester.widget<Material>(sheet).color,
      light.colorScheme.surfaceContainerLow,
    );
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Material>(sheet).color,
      dark.colorScheme.surfaceContainerHigh,
    );
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Material>(sheet).color,
      light.colorScheme.surfaceContainerLow,
    );
  });
}
