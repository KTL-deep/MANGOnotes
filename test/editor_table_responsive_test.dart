import 'package:folio/editor/table_block.dart';
import 'package:folio/library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Responsive automatic table width, narrow grid scroll and manual width persistence', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final lib = Library();
    addTearDown(lib.dispose);
    final block = <String,dynamic>{
      'id':'responsive-grid','type':'table',
      'cells':[['One','Two'],['Three','Four']],
    };
    await tester.pumpWidget(MaterialApp(
      theme:ThemeData(platform: TargetPlatform.android),
      home:Scaffold(body:Padding(padding:const EdgeInsets.symmetric(horizontal:16),
        child:TableBlockWidget(block:block,lib:lib,restoreVersion:0,onChanged:(){},onConvertToText:(){}))),
    ));
    final state=tester.state<TableBlockWidgetState>(find.byType(TableBlockWidget));
    double width() => tester.getRect(find.byType(Table)).width;
    for(final viewport in [390.0,1280.0,320.0]) {
      tester.view.physicalSize=Size(viewport,800);
      await tester.pumpAndSettle();
      expect(width(),closeTo(viewport-32,1));
      expect(block['colWidths'],isNull);
    }
    for(var i=0;i<5;i++) { state.insertColumnAt(state.colCount); }
    await tester.pumpAndSettle();
    expect(state.colCount,7);
    expect(width(),closeTo(7*72,1));
    expect(block['colWidths'],isNull);
    tester.view.physicalSize=const Size(1280,800);
    await tester.pumpAndSettle();
    expect(width(),closeTo(1248,1));
    state.resizeColumn(0,100);
    await tester.pumpAndSettle();
    final manual=List.of(block['colWidths'] as List);
    final manualWidth=width();
    tester.view.physicalSize=const Size(320,800);
    await tester.pumpAndSettle();
    expect(width(),closeTo(manualWidth,1));
    expect(block['colWidths'],manual);
    expect(tester.takeException(),isNull);
  });
}

