import 'package:flutter/gestures.dart';
import 'package:folio/editor/table_block.dart';
import 'package:folio/library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for(final phone in [true,false]){
    for(final dark in [true,false]){
      testWidgets('Clean table grid selects and resizes from menu without stealing cell taps: phone=$phone dark=$dark',
          (tester) async {
        tester.view.physicalSize=Size(phone?320:850,800);
        tester.view.devicePixelRatio=1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final lib=Library();
        addTearDown(lib.dispose);
        final block=<String,dynamic>{
          'id':'synthetic-table',
          'type':'table',
          'cells':[
            ['Name QA','Quoted "yes"'],
            ['Row','Top\nBottom'],
          ],
        };
        var edits=0;
        await tester.pumpWidget(MaterialApp(
            theme:ThemeData(
              brightness:dark?Brightness.dark:Brightness.light,
              platform:phone?TargetPlatform.android:TargetPlatform.windows,
            ),
            home:Scaffold(body:Padding(
              padding:const EdgeInsets.symmetric(horizontal:16),
              child:TableBlockWidget(block:block,lib:lib,restoreVersion:0,
                  onChanged:()=>edits++,onConvertToText:(){}),
            )),
        ));
        await tester.pumpAndSettle();
        final table=tester.widget<Table>(find.byType(Table));
        final border=table.border!;
        expect(border.top.width,1);
        expect(border.horizontalInside.width,1);
        expect(border.verticalInside.width,1);
        expect(table.children.length,2);
        expect(table.children.every((r)=>r.children.length==2),isTrue);
        expect(find.byKey(const ValueKey('tbl-col-synthetic-table-0')),findsNothing);
        expect(find.byKey(const ValueKey('tbl-row-synthetic-table-1')),findsNothing);
        expect(find.byKey(const ValueKey('tbl-width-resize-synthetic-table')),findsNothing);
        final state=tester.state<TableBlockWidgetState>(find.byType(TableBlockWidget));
        final cell=find.byKey(const ValueKey('synthetic-table-1-0'));
        await tester.tap(cell);
        await tester.pumpAndSettle();
        expect(state.anchorRow,1);
        expect(state.anchorCol,0);
        Future<void> action(String label) async {
          if(label=='Insert column right') {
            await tester.tap(find.byKey(const ValueKey('tbl-add-col-synthetic-table')));
            await tester.pumpAndSettle();
            return;
          }
          final menu=label.startsWith('Select')?'select':label.startsWith('Remove')?'delete':'menu';
          await tester.tap(find.byKey(ValueKey('tbl-$menu-synthetic-table')));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }
        await action('Select row');
        expect(state.minRow,1);
        expect(state.maxCol,1);
        await action('Select column');
        expect(state.minCol,0);
        expect(state.maxRow,1);
        await action('Select table');
        expect(state.maxCol,1);
        expect(state.maxRow,1);
        // Default widths use the whole available viewport, equally.
        final tableRect=tester.getRect(find.byType(Table));
        expect(tableRect.width,closeTo((phone?320:850)-32,1));
        await action('Insert column right');
        expect(block['colWidths'],isNull);
        final inserted=tester.widget<Table>(find.byType(Table));
        expect(inserted.children.first.children.length,3);
        expect(tester.getRect(find.byType(Table)).width,closeTo(tableRect.width,1));
        await tester.tap(find.byKey(const ValueKey('synthetic-table-0-1')));
        await tester.pumpAndSettle();
        await action('Remove column');
        // Remove the just inserted empty column using the selected coordinate.
        expect(block['colWidths'],isNull);
        final first=find.byKey(const ValueKey('synthetic-table-0-0'));
        final second=find.byKey(const ValueKey('synthetic-table-0-1'));
        final nextRow=find.byKey(const ValueKey('synthetic-table-1-0'));
        final originalTop=tester.getTopLeft(nextRow).dy;
        await tester.enterText(first, 'A very long line with words and a\nsecond and third\nline plus AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(nextRow).dy,greaterThan(originalTop));
        expect(tester.getTopLeft(second).dy,tester.getTopLeft(first).dy);
        await tester.enterText(first,'Name QA');
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(nextRow).dy,closeTo(originalTop,1));
        await tester.enterText(second,'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(nextRow).dy,greaterThan(originalTop));
        await tester.enterText(second,'Quoted "yes"');
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(nextRow).dy,closeTo(originalTop,1));
        await tester.tap(first);
        await tester.pumpAndSettle();
        if(phone) {
          await tester.longPress(first);
        } else {
          final g=await tester.startGesture(tester.getCenter(first),kind:PointerDeviceKind.mouse,buttons:kSecondaryMouseButton);
          await g.up();
        }
        await tester.pumpAndSettle();
        final ctx=find.text('Table actions');
        if(ctx.evaluate().isNotEmpty) {
          await tester.tap(ctx.first);
          await tester.pumpAndSettle();
        }
        expect(find.text('Select row'),findsOneWidget);
        await tester.ensureVisible(find.text('Select row'));
        await tester.tap(find.text('Select row'));
        await tester.pumpAndSettle();
        final boundary=find.byKey(const ValueKey('tbl-grid-resize-synthetic-table-0'));
        final previousEdits=edits;
        final beforeWidth=tester.getRect(find.byType(Table)).width;
        await tester.drag(boundary,const Offset(30,0));
        await tester.pumpAndSettle();
        expect(edits,previousEdits+1);
        expect(tester.getRect(find.byType(Table)).width,closeTo(beforeWidth,1));
        expect(block['colWidths'],isNotNull);
        await action('Column width');
        final slider=find.byType(Slider);
        expect(slider,findsOneWidget);
        tester.widget<Slider>(slider).onChanged!(300);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();
        expect((block['colWidths'] as List)[state.anchorCol] as double,300);
        expect(edits,greaterThan(0));
        expect(block['cells'],[
          ['Name QA','Quoted "yes"'],
          ['Row','Top\nBottom'],
        ]);
        expect(tester.takeException(),isNull);
      });
    }
  }
}
