import 'dart:io';

const _markerName='.mangonotes-drive-qa';
const _markerValue='mangonotes-drive-qa-v1';

/// A Windows QA portable can only initialize a fresh, explicit/portable
/// location or reopen one previously marked as QA. Never open an ordinary
/// library under the test build, and never open the test DB in production.
Future<void> verifyDriveQaProfile(String path,{
  required bool qa,required bool isolated,
}) async {
  final base=Directory(path);
  final marker=File('$path${Platform.pathSeparator}$_markerName');
  if(await marker.exists()) {
    if(!qa || !isolated || await marker.readAsString()!=_markerValue) {
      throw StateError('This is a Google Drive test library. Open it only in the isolated MANGOnotes Test portable build.');
    }
    return;
  }
  if(!qa)return;
  if(!isolated) {
    throw StateError('MANGOnotes Test requires a new portable folder or explicit --data-dir. The normal library was not opened.');
  }
  const sensitive={
    'folio.sqlite','folio.sqlite-wal','folio.sqlite-shm',
    '.google-drive-auth.enc','attachments','attachment_cleanup',
  };
  if(await base.exists()) {
    await for(final item in base.list(followLinks:false)) {
      final name=item.uri.pathSegments.where((x)=>x.isNotEmpty).last;
      if(sensitive.contains(name.toLowerCase())) {
        throw StateError('This folder already contains a normal library. Use a new empty folder for MANGOnotes Test.');
      }
    }
  }
  await base.create(recursive:true);
  await marker.writeAsString(_markerValue,flush:true);
}
