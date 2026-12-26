import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/theme.dart';

void main() {
  test('Muted note previews retain contrast on grouped and selected surfaces', () {
    for(final dark in [false,true]) {
      for(final accent in ['amber','blue','#000000','#FFFFFF','#FF0000','#00FF00']) {
        final cs=FolioTheme.build(dark:dark,accentId:accent).colorScheme;
        for(final base in [cs.surface, cs.surfaceContainerLow, cs.surfaceContainerHigh]) {
          for(final alpha in [0.0,.18,.26]) {
            final bg=Color.alphaBlend(cs.primary.withValues(alpha:alpha),base);
            final muted=FolioTheme.notePreviewColor(cs.onSurfaceVariant,bg);
            expect(FolioTheme.contrastRatio(muted,bg),greaterThanOrEqualTo(4.5));
            if(FolioTheme.contrastRatio(cs.onSurfaceVariant,bg)>4.8) {
              expect(FolioTheme.contrastRatio(muted,bg),
                  lessThan(FolioTheme.contrastRatio(cs.onSurfaceVariant,bg)));
            }
          }
        }
      }
    }
  });
}
