import 'package:folio/editor/table_block.dart';
import 'package:folio/library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for(final phone in [true,false]){
    for(final dark in [true,false]){
      testWidgets('Compact table rails select and resize without stealing cell taps: phone=$phone dark=$dark',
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
        final col=find.byKey(const ValueKey('tbl-col-synthetic-table-0'));
        final row=find.byKey(const ValueKey('tbl-row-synthetic-table-1'));
        final colGrip=find.byKey(const ValueKey('tbl-col-resize-synthetic-table-0'));
        final fullGrip=find.byKey(const ValueKey('tbl-width-resize-synthetic-table'));
        expect(tester.getSize(col).height,12);
        expect(tester.getSize(row).width,14);
        expect(tester.getSize(row).height,greaterThanOrEqualTo(40));
        expect(tester.getSize(colGrip).width,10);
        expect(tester.getSize(fullGrip).width,12);
        // Whole narrow rail is tappable; the line itself is not the hit target.
        await tester.tapAt(tester.getTopLeft(row)+const Offset(5,5));
        await tester.pumpAndSettle();
        final state=tester.state<TableBlockWidgetState>(find.byType(TableBlockWidget));
        expect(state.minRow,1);
        expect(state.maxCol,1);
        await tester.tapAt(tester.getTopLeft(col)+const Offset(5,5));
        await tester.pumpAndSettle();
        expect(state.minCol,0);
        expect(state.maxRow,1);
        // A cell near the rail remains an ordinary editable cell, not a row gesture.
        final cell=find.byWidgetPredicate((w) => w is TextFormField && w.key == const ValueKey('synthetic-table-1-0'));
        await tester.tapAt(tester.getTopLeft(cell)+const Offset(3,10));
        await tester.pumpAndSettle();
        expect(state.anchorRow,1);
        expect(state.anchorCol,0);
        expect(state.endRow,1);
        expect(state.endCol,0);
        // Resize by dragging the left side of the preserved 10 dp zone.
        final before=tester.getSize(col).width;
        final start=tester.getTopLeft(colGrip)+const Offset(2,6);
        await tester.dragFrom(start,const Offset(30,0));
        await tester.pumpAndSettle();
        expect(block['colWidths'],isNotNull);
        expect((block['colWidths'] as List).first as double,greaterThan(before));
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
