import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/google_drive_qa_profile.dart';

void main(){
  test('QA fresh profile marker, reopen, block normal build and existing normal DB',()async{
    final tmp=await Directory.systemTemp.createTemp('mango-qa-profile-test');
    try{
      final fresh=Directory('${tmp.path}/fresh');
      await expectLater(verifyDriveQaProfile(fresh.path,qa:true,isolated:false),throwsStateError);
      expect(await fresh.exists(),false);
      await verifyDriveQaProfile(fresh.path,qa:true,isolated:true);
      final marker=File('${fresh.path}/.mangonotes-drive-qa');
      expect(await marker.readAsString(),'mangonotes-drive-qa-v1');
      final db=File('${fresh.path}/folio.sqlite');
      await db.writeAsBytes([1,2,3]);
      await verifyDriveQaProfile(fresh.path,qa:true,isolated:true);
      await expectLater(verifyDriveQaProfile(fresh.path,qa:false,isolated:true),throwsStateError);
      expect(await db.readAsBytes(),[1,2,3]);
      final normal=Directory('${tmp.path}/normal')..createSync();
      final normalDb=File('${normal.path}/folio.sqlite')..writeAsBytesSync([5,6,7]);
      await verifyDriveQaProfile(normal.path,qa:false,isolated:false);
      await expectLater(verifyDriveQaProfile(normal.path,qa:true,isolated:true),throwsStateError);
      expect(await normalDb.readAsBytes(),[5,6,7]);
      expect(await File('${normal.path}/.mangonotes-drive-qa').exists(),false);
    }finally{await tmp.delete(recursive:true);}
  });
}
