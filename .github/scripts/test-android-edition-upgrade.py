#!/usr/bin/env python3
"""Synthetic standard -> speech -> standard in-place Android edition upgrade."""
from __future__ import annotations
import argparse, os, re, sqlite3, tempfile, subprocess, time, hashlib, json
from pathlib import Path
from upgrade_fixture import seed, ready, legacy_settings, NOTE_ID, TITLE, BODY, FILE, DATABASE
from importlib.machinery import SourceFileLoader
from importlib.util import spec_from_loader, module_from_spec
loader=SourceFileLoader("upgrade",str(Path(__file__).with_name("test-android-upgrade.py")))
spec=spec_from_loader(loader.name,loader); existing=module_from_spec(spec);loader.exec_module(existing)
adb=existing.adb; launch=existing.launch; initial=existing.wait_for_initial_database; snapshot=existing.snapshot
APP=existing.APP
FOLDER_ID='release-qa-custom-folder'
FOLDER_NAME='Synthetic travel folder'
ACCOUNT='synthetic-android-edition-account'
ROOT='synthetic-android-edition-root'
SCOPE=hashlib.sha256(ACCOUNT.encode()).hexdigest()
BASELINE_SCOPE=hashlib.sha256(json.dumps([ACCOUNT,ROOT],separators=(',',':')).encode()).hexdigest()
DRIVE={
 'googleDriveAccountId':ACCOUNT,
 'googleDriveAccountEmail':'synthetic@example.invalid',
 'googleDriveFolderId':ROOT,
 'googleDriveHasHistory':'true',
 'googleDriveSyncOnStartup':'false',
 'googleDriveSyncOnEdit':'true',
 'driveRoot:'+SCOPE:ROOT,
 'drivePendingRoot:'+SCOPE:ROOT,
 'driveV1:'+BASELINE_SCOPE:json.dumps({'n:'+NOTE_ID:'b'*64},separators=(',',':')),
}
def verify(db,cipher,provider,pending):
    with sqlite3.connect(db) as db:
        for key,value in {**legacy_settings(cipher,True),**DRIVE}.items():
            actual=db.execute('SELECT value FROM settings WHERE id=?',(key,)).fetchone()
            if actual!=(value,): raise ValueError(f'Edition changed stored setting: {key}')
        expect_provider=(provider,)
        expect_pending=('true',) if pending else None
        actual_provider=db.execute("SELECT value FROM settings WHERE id='syncProvider'").fetchone()
        actual_pending=db.execute("SELECT value FROM settings WHERE id='syncProviderChoicePending'").fetchone()
        if not pending and actual_pending==('false',):actual_pending=None
        if actual_provider!=expect_provider or actual_pending!=expect_pending:
            raise ValueError('Provider selection did not match expected paused/active state')
        folder=db.execute("SELECT payload FROM records WHERE kind='folder' AND id=?",(FOLDER_ID,)).fetchone()
        if not folder or json.loads(folder[0]).get('name')!=FOLDER_NAME:raise ValueError('Custom folder changed')
        import base64
        r=db.execute("SELECT payload FROM records WHERE kind='note' AND id=?",(NOTE_ID,)).fetchone()
        if not r:raise ValueError('Missing note')
        note=json.loads(r[0])
        if note['folder']!=FOLDER_ID or note['title']!=TITLE or not any(b['type']=='text' and b.get('text')==BODY for b in note['blocks']):
            raise ValueError('Note changed')
        blocks=[b for b in note['blocks'] if b['type']=='file' and b['name']=='upgrade-fixture.txt']
        if len(blocks)!=1:raise ValueError('Missing or duplicated attachment')
        b=blocks[0]
        if b.get('data'):
            if base64.b64decode(b['data'])!=FILE:raise ValueError('Changed attachment')
        else:
            rel=Path(b['relPath'])
            if len(rel.parts)!=2 or rel.parts[0]!='attachments': raise ValueError('Invalid attachment path')
            if existing.pull(rel.as_posix())!=FILE:raise ValueError('Changed externalized attachment')
def wait_for_provider(provider,pending):
    # Snapshot while the actual app is alive and wait for SQLite's atomic
    # startup transition. A checkpoint changing mid-copy can invalidate a
    # snapshot temporarily, so retry rather than treating it as state.
    for _ in range(40):
        try:
            with tempfile.TemporaryDirectory() as t:
                db=sqlite3.connect(snapshot(Path(t)))
                try:
                    actual=db.execute("SELECT value FROM settings WHERE id='syncProvider'").fetchone()
                    choice=db.execute("SELECT value FROM settings WHERE id='syncProviderChoicePending'").fetchone()
                    if actual==(provider,) and (choice==('true',) if pending else choice in (None,('false',))):return
                finally:db.close()
        except (sqlite3.Error,OSError,RuntimeError):pass
        time.sleep(1)
    raise RuntimeError('Timed out waiting for persisted provider transition')
def instrumentation(method,flag):
    testclass=f'{APP}.TinyAsrEditionInstrumentedTest'
    r=adb('shell','am','instrument','-w','-e','class',f'{testclass}#{method}','-e',flag,'true',existing.TEST_RUNNER)
    if b'OK (1 test)' not in r.stdout or b'FAILURES' in r.stdout:
        raise RuntimeError('Android edition instrumented check failed: '+r.stdout.decode(errors='replace')[-3500:])
def main():
    p=argparse.ArgumentParser()
    p.add_argument('standard',type=Path);p.add_argument('speech',type=Path)
    p.add_argument('standard_test',type=Path);p.add_argument('speech_test',type=Path)
    p.add_argument('wav',type=Path)
    a=p.parse_args()
    if os.getenv('GITHUB_ACTIONS')!='true' or not re.fullmatch(r'emulator-\d+',adb('get-serialno').stdout.decode().strip()) or adb('shell','getprop','ro.kernel.qemu').stdout.strip()!=b'1':
        raise ValueError('Disposable CI emulator required')
    if b'package:' in adb('shell','pm','path',APP,required=False).stdout:
        raise ValueError('Already installed: not a fresh emulator')
    # No real sign-ins; disable both network radios before installing the app.
    adb('shell','svc','wifi','disable');adb('shell','svc','data','disable')
    with tempfile.TemporaryDirectory() as t:
        temp=Path(t)
        previous=Path(os.environ['RUNNER_TEMP'])/'mango-previous-debug-x64.apk'
        if not previous.is_file():raise ValueError('Previous stable APK missing')
        adb('install',str(previous));launch();initial();adb('shell','am','force-stop',APP)
        adb('install','-t',str(a.standard_test))
        existing.instrument('seedLegacyCredential','mangoLegacyUpgradeSeed')
        cipher=existing.pull(existing.CIPHER_FILE).decode()
        adb('shell','run-as',APP,'rm','-f','files/'+existing.CIPHER_FILE)
        adb('shell','am','force-stop',APP)
        pre=temp/'pre';pre.mkdir();before=snapshot(pre)
        if not ready(before):raise ValueError('App did not initialize DB')
        seed(before,cipher,True)
        with sqlite3.connect(before) as db:
            db.executemany('INSERT OR REPLACE INTO settings (id,value) VALUES (?,?)',{**DRIVE,'syncProvider':'googleDrive'}.items())
            folder={'id':FOLDER_ID,'name':FOLDER_NAME,'parent':None,'rule':None,'order':1,'updated':1735689600000,'removed':False}
            db.execute("INSERT INTO records (id,kind,payload) VALUES (?,'folder',?)",(FOLDER_ID,json.dumps(folder)))
            note=json.loads(db.execute("SELECT payload FROM records WHERE id=?",(NOTE_ID,)).fetchone()[0]);note['folder']=FOLDER_ID
            db.execute("UPDATE records SET payload=? WHERE id=?",(json.dumps(note),NOTE_ID))
            db.commit();db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchall()
        adb('shell','run-as',APP,'rm','-f','files/folio.sqlite-wal','files/folio.sqlite-shm')
        adb('shell','run-as',APP,'sh','-c',"'cat > files/folio.sqlite'",data=before.read_bytes())
        adb('install','-r',str(a.standard));launch();initial();wait_for_provider('none',True);adb('shell','am','force-stop',APP)
        new=temp/'new';new.mkdir();verify(snapshot(new),cipher,'none',True)
        existing.instrument('verifyLegacyCredential','mangoLegacyUpgradeVerify')
        instrumentation('standardExcludesVoiceEngine','mangoStandardEdition')
        # In-place, same user data and Android Keystore, no downgrade flag.
        adb('install','-r',str(a.speech));adb('install','-r','-t',str(a.speech_test))
        launch();initial();wait_for_provider('none',True);adb('shell','am','force-stop',APP)
        post=temp/'voice';post.mkdir();verify(snapshot(post),cipher,'none',True)
        existing.instrument('verifyLegacyCredential','mangoLegacyUpgradeVerify')
        instrumentation('speechDecodesExistingM4aAndExcludesGms','mangoSpeechEdition')
        for language in ('english','russian','ukrainian'):
            filename='tinyasr-fixture-'+language+'.wav'
            a.wav.with_name(filename).write_bytes(existing.pull(filename))
            adb('shell','run-as',APP,'rm','-f','files/'+filename)
        adb('shell','am','force-stop',APP)
        adb('install','-r',str(a.standard));adb('install','-r','-t',str(a.standard_test))
        launch();initial();wait_for_provider('none',True);adb('shell','am','force-stop',APP)
        end=temp/'standard';end.mkdir();verify(snapshot(end),cipher,'none',True)
        existing.instrument('verifyLegacyCredential','mangoLegacyUpgradeVerify')
        instrumentation('standardExcludesVoiceEngine','mangoStandardEdition')
        print('Standard -> Mango Voice -> Standard: app data, native-protected credential, Drive and WebDAV settings, provider paused pending explicit choice, custom folder and note/attachment retained.')
if __name__=='__main__':main()
