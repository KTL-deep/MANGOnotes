import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:folio/ui/quick_note_window.dart';

class _Library extends Library {
  final quick=Note(id:'synthetic-quick',title:'Draft',
      blocks:[{'id':'body','type':'text','text':'Unsaved synthetic text'}]);
  Completer<void>? gate;
  bool retrySucceeds=false;
  int flushes=0,retries=0;
  _Library() { language='en'; notes.add(quick); }
  @override
  Note openOrCreateQuickNote({bool forceNew=false})=>quick;
  @override
  void changed(Note note) => notifyListeners();
  @override
  Future<void> flush() async { flushes++; await gate?.future; }
  @override
  Future<void> retrySaving() async { retries++; if(retrySucceeds) saveFailed=false; }
}

void main() {
  testWidgets('Native hotkey hide acknowledgement waits for flush and refuses failed saves',
    (t) async {
      final lib=_Library();
      addTearDown(lib.dispose);
      final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final responses=<Map<String,dynamic>>[];
      messenger.setMockDecodedMessageHandler(Native.channel,(raw) async {
        final data=jsonDecode(raw!) as Map<String,dynamic>;
        if(data['method']=='quickNoteHideReply') responses.add(Map<String,dynamic>.from(data['args']));
        return jsonEncode({'value':true});
      });
      addTearDown(()=>messenger.setMockDecodedMessageHandler(Native.channel,null));
      await t.pumpWidget(QuickNoteApp(lib:lib)); await t.pumpAndSettle();
      Future<void> request(String token) => messenger.handlePlatformMessage(
        Native.channel.name, const StringCodec().encodeMessage(jsonEncode({
          'event':'quickNoteHideRequested','token':token,
        })),(_){});
      lib.gate=Completer<void>();
      final waiting=request('first');
      await t.pump();
      expect(responses,isEmpty);
      expect(lib.flushes,greaterThan(0));
      lib.gate!.complete();
      await waiting; await t.pumpAndSettle();
      expect(responses.single,{'token':'first','ready':true});
      lib.saveFailed=true;
      await request('unsaved'); await t.pumpAndSettle();
      expect(responses.last,{'token':'unsaved','ready':false});
      expect(lib.retries,1);
      expect(lib.quick.blocks.single['text'],'Unsaved synthetic text');
      lib.retrySucceeds=true;
      await request('retry'); await t.pumpAndSettle();
      expect(responses.last,{'token':'retry','ready':true});
      expect(lib.retries,2);
      expect(find.byType(QuickNoteApp),findsOneWidget);
    },variant:TargetPlatformVariant({TargetPlatform.windows}));
}
