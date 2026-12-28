#!/usr/bin/env python3
"""Independent v1.11.0 Standard/Voice debug installations -> unified Mango upgrades."""
from __future__ import annotations
import argparse, os, re, sqlite3, tempfile, time, hashlib, json, base64
from pathlib import Path
from contextlib import closing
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
    with closing(sqlite3.connect(db)) as db:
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
def seed_profile(before, cipher, provider, pending):
    # The v1.11.0 application may already persist a provider, unlike the
    # legacy-v1.9 fixture. Replace that setting only in this synthetic clone.
    with closing(sqlite3.connect(before)) as db:
        db.execute("DELETE FROM settings WHERE id IN ('syncProvider','syncProviderChoicePending')")
        db.commit()
    seed(before,cipher,True)
    with closing(sqlite3.connect(before)) as db:
        settings={**DRIVE,'syncProvider':provider}
        if pending:settings['syncProviderChoicePending']='true'
        db.executemany('INSERT OR REPLACE INTO settings (id,value) VALUES (?,?)',settings.items())
        folder={'id':FOLDER_ID,'name':FOLDER_NAME,'parent':None,'rule':None,'order':1,'updated':1735689600000,'removed':False}
        db.execute("INSERT INTO records (id,kind,payload) VALUES (?,'folder',?)",(FOLDER_ID,json.dumps(folder)))
        note=json.loads(db.execute("SELECT payload FROM records WHERE id=?",(NOTE_ID,)).fetchone()[0]);note['folder']=FOLDER_ID
        db.execute("UPDATE records SET payload=? WHERE id=?",(json.dumps(note),NOTE_ID))
        db.commit();db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchall()

def upgrade(previous, candidate, candidate_test, provider,pending, expected_provider,expected_pending, wav=None):
    if b'package:' in adb('shell','pm','path',APP,required=False).stdout:
        raise ValueError('Previous profile is not clean')
    with tempfile.TemporaryDirectory() as t:
        temp=Path(t)
        adb('install',str(previous));launch();initial();adb('shell','am','force-stop',APP)
        adb('install','-t',str(candidate_test))
        existing.instrument('seedLegacyCredential','mangoLegacyUpgradeSeed')
        cipher=existing.pull(existing.CIPHER_FILE).decode()
        adb('shell','run-as',APP,'rm','-f','files/'+existing.CIPHER_FILE)
        existing.instrument('seedArchivedDriveCredential','mangoArchivedDriveSeed')
        auth=existing.pull('.google-drive-auth.enc')
        adb('shell','am','force-stop',APP)
        pre=temp/'pre';pre.mkdir();before=snapshot(pre)
        if not ready(before):raise ValueError('Previous app did not initialize DB')
        seed_profile(before,cipher,provider,pending)
        adb('shell','run-as',APP,'rm','-f','files/folio.sqlite-wal','files/folio.sqlite-shm')
        seeded=before.read_bytes()
        # Windows adb stdin treats binary 0x1a as EOF. ASCII transport is
        # lossless on either platform; verify the exact bytes before upgrade.
        adb('shell','run-as',APP,'sh','-c',"'base64 -d > files/folio.sqlite'",data=base64.b64encode(seeded))
        if existing.pull(DATABASE)!=seeded:
            raise ValueError('Synthetic database transfer was not byte-identical')
        # Android itself must permit upgrade: no -d, uninstall or reset here.
        adb('install','-r',str(candidate));launch();initial();wait_for_provider(expected_provider,expected_pending)
        adb('shell','am','force-stop',APP)
        after=temp/'after';after.mkdir();verify(snapshot(after),cipher,expected_provider,expected_pending)
        if existing.pull('.google-drive-auth.enc')!=auth:
            raise ValueError('Archived encrypted Google credential changed')
        existing.instrument('verifyLegacyCredential','mangoLegacyUpgradeVerify')
        existing.instrument('verifyArchivedDriveCredential','mangoArchivedDriveVerify')
        # Verify the next cold launch cannot automatically select a different
        # cloud after an archived Google provider was paused.
        adb('shell','am','force-stop',APP);launch();initial();wait_for_provider(expected_provider,expected_pending)
        adb('shell','am','force-stop',APP)
        again=temp/'again';again.mkdir();verify(snapshot(again),cipher,expected_provider,expected_pending)
        if existing.pull('.google-drive-auth.enc')!=auth:
            raise ValueError('Archived credential changed after cold launch')
        if wav:
            instrumentation('speechDecodesExistingM4aAndExcludesGms','mangoSpeechEdition')
            for language in ('english','russian','ukrainian'):
                filename='tinyasr-fixture-'+language+'.wav'
                wav.with_name(filename).write_bytes(existing.pull(filename))
                adb('shell','run-as',APP,'rm','-f','files/'+filename)
        adb('shell','am','force-stop',APP)
    # Only after the successful independent scenario, remove this synthetic
    # profile to exercise another previous edition from scratch.
    adb('uninstall',APP);adb('uninstall',APP+'.test',required=False)
    print(f'{previous.name}: {provider}/{pending} -> {expected_provider}/{expected_pending}; notes, folder, attachment, WebDAV credential/settings, Drive metadata/auth and baselines retained.')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('previous_standard',type=Path);p.add_argument('previous_voice',type=Path)
    p.add_argument('unified',type=Path);p.add_argument('unified_test',type=Path)
    p.add_argument('wav',type=Path)
    p.add_argument('--local-disposable-serial',help='Explicit local dedicated AVD serial; ANDROID_SERIAL must match')
    a=p.parse_args()
    if os.getenv('GITHUB_ACTIONS')!='true':
        if not a.local_disposable_serial or os.getenv('ANDROID_SERIAL')!=a.local_disposable_serial:
            raise ValueError('Explicit dedicated local AVD selection required')
        if not re.fullmatch(r'emulator-\d+',a.local_disposable_serial):raise ValueError('Local physical devices refused')
    serial=adb('get-serialno').stdout.decode().strip()
    if not re.fullmatch(r'emulator-\d+',serial) or adb('shell','getprop','ro.kernel.qemu').stdout.strip()!=b'1':
        raise ValueError('Disposable Android emulator required')
    if a.local_disposable_serial and serial!=a.local_disposable_serial:
        raise ValueError('Wrong emulator serial')
    if adb('shell','getprop','ro.product.cpu.abi').stdout.strip()!=b'x86_64':
        raise ValueError('x86_64 CI emulator required')
    if b'package:' in adb('shell','pm','path',APP,required=False).stdout:
        raise ValueError('Already installed: not a fresh emulator')
    for path in (a.previous_standard,a.previous_voice,a.unified,a.unified_test):
        if not path.is_file():raise ValueError('Required APK missing: '+path.name)
    # No real sign-ins or external cloud contact.
    adb('shell','svc','wifi','disable');adb('shell','svc','data','disable')
    upgrade(a.previous_standard,a.unified,a.unified_test,'googleDrive',False,'none',True)
    upgrade(a.previous_standard,a.unified,a.unified_test,'webdav',False,'webdav',False)
    upgrade(a.previous_voice,a.unified,a.unified_test,'none',True,'none',True)
    upgrade(a.previous_voice,a.unified,a.unified_test,'webdav',False,'webdav',False,a.wav)
    print('Four independent Android v1.11.0 edition/profile upgrades passed.')
if __name__=='__main__':main()
