import 'package:flutter/material.dart';
import '../data/note_grouping.dart';

/// One compact, scrollable dialog for both criterion and direction.
Future<NoteGrouping?> showNoteGroupingDialog(BuildContext context,
    {required bool russian, required NoteGrouping initial}) {
  String t(String en,String ru)=>russian?ru:en;
  var criterion=initial.criterion;
  var ascending=initial.ascending;
  return showDialog<NoteGrouping>(
    context:context,
    builder:(ctx)=>StatefulBuilder(builder:(ctx,setState){
      final cs=Theme.of(ctx).colorScheme;
      Widget option({
        required Key key, required String label, required bool selected,
        required VoidCallback onTap,
      }) => Semantics(
        checked:selected, inMutuallyExclusiveGroup:true, button:true,
        child:InkWell(
          key:key, onTap:onTap, borderRadius:BorderRadius.circular(8),
          child:ConstrainedBox(
            constraints:const BoxConstraints(minHeight:48),
            child:Padding(
              padding:const EdgeInsets.symmetric(horizontal:6,vertical:3),
              child:Row(children:[
                Icon(selected?Icons.radio_button_checked:Icons.radio_button_unchecked,
                  color:selected?cs.primary:cs.onSurfaceVariant,size:20),
                const SizedBox(width:10),
                Expanded(child:Text(label)),
              ]),
            ),
          ),
        ),
      );
      return AlertDialog(
        key:const ValueKey('note-grouping-dialog'),
        title:Text(t('Grouping','Группировка')),
        content:SingleChildScrollView(child:Column(
          mainAxisSize:MainAxisSize.min,
          crossAxisAlignment:CrossAxisAlignment.stretch,
          children:[
            for(final item in [
              (NoteGroupingCriterion.created,t('Date created','Дата создания')),
              (NoteGroupingCriterion.updated,t('Date edited','Дата последнего редактирования')),
              (NoteGroupingCriterion.title,t('Title','Название')),
              (NoteGroupingCriterion.tag,t('Tag','Тег')),
              (NoteGroupingCriterion.folder,t('Folder','Папка')),
            ])
              option(key:ValueKey('group-criterion-${item.$1.name}'),
                label:item.$2,selected:criterion==item.$1,
                onTap:()=>setState(()=>criterion=item.$1)),
            const Divider(height:12),
            Padding(padding:const EdgeInsets.fromLTRB(6,4,0,2),
              child:Text(t('Order','Сортировка'),
                style:TextStyle(color:cs.onSurfaceVariant,fontWeight:FontWeight.w600))),
            option(key:const ValueKey('group-order-asc'),
              label:t('Ascending','По возрастанию'),selected:ascending,
              onTap:()=>setState(()=>ascending=true)),
            option(key:const ValueKey('group-order-desc'),
              label:t('Descending','По убыванию'),selected:!ascending,
              onTap:()=>setState(()=>ascending=false)),
          ],
        )),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(t('Cancel','Отмена'))),
          FilledButton(key:const ValueKey('apply-note-grouping'),
            onPressed:()=>Navigator.pop(ctx,(criterion:criterion,ascending:ascending)),
            child:Text(t('Apply','Применить'))),
        ],
      );
    }),
  );
}
