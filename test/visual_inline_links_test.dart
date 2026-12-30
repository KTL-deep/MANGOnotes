import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/visual_inline.dart';
void main(){
  TextEditingValue at(String s)=>TextEditingValue(text:s,selection:TextSelection.collapsed(offset:s.length));
  test('wiki alias and external link become native mark at the caret',(){
    final w=VisualInline.tryComplete(at('Ешь [[ТЗ|манго]]'),[{'a':9,'b':14,'s':'bold'}],noteStyle:(t,a)=>t=='ТЗ' && a?'note:12':null)!;
    expect(w.value.text,'Ешь манго');
    expect(w.value.selection.end,9);
    expect(w.marks.last,{'a':4,'b':9,'s':'note:12'});
    final l=VisualInline.tryComplete(at('[Пример](https://example.org/a_(b))'),[])!;
    expect(l.value.text,'Пример');
    expect(l.marks.single['s'],'url:https://example.org/a_(b)');
  });
  test('unresolved, private, incomplete, embeds, escapes and code stay literal',(){
    for(final s in [r'\[A](https://x.ru)','![A](https://x.ru)','[A](ftp://x.ru)','`[A](https://x.ru)','[[Без совпадений]]','[A](https://x.ru']) {
      expect(VisualInline.tryComplete(at(s),[]),isNull,reason:s);
    }
    const s='[A](https://x.ru)';
    expect(VisualInline.tryComplete(at(s),[{'a':0,'b':1,'s':'mono'}]),isNull);
    expect(VisualInline.tryComplete(at(s).copyWith(composing:const TextRange(start:1,end:3)),[]),isNull);
  });
}
