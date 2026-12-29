#!/usr/bin/env python3
"""Generate *synthetic* APK fixtures for the native updater instrumentation test.
Only Android emulator/debug signing: never accept a production keystore path.
Run after debug build has created ~/.android/debug.keystore; use --output under
android/app build/generated/androidUpdateFixtures (Gradle source set below).
"""
from pathlib import Path
import argparse, os, re, shutil, subprocess, tempfile, zipfile


def run(*args):
    subprocess.run([str(x) for x in args], check=True, stdout=subprocess.DEVNULL)


def executable(root, name):
    return root / (name + ('.bat' if os.name == 'nt' and name == 'apksigner' else '.exe' if os.name == 'nt' else ''))


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--sdk', required=True, type=Path)
    p.add_argument('--output', required=True, type=Path)
    p.add_argument('--version-code', default=1000000, type=int)
    args = p.parse_args()
    sdk = args.sdk.resolve()
    tool = max((x for x in (sdk/'build-tools').iterdir() if re.fullmatch(r'\d+\.\d+\.\d+', x.name) and executable(x,'aapt2').is_file()), key=lambda x: tuple(map(int,x.name.split('.'))))
    platform = max((x for x in (sdk/'platforms').iterdir() if x.name.removeprefix('android-').isdigit()), key=lambda x: int(x.name[8:]))
    debug = Path.home()/'.android'/'debug.keystore'
    if not debug.is_file(): raise SystemExit('Build the local debug APK first; standard debug key is missing.')
    target = args.output.resolve(); target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='mango-update-fixture-') as tmp:
        work = Path(tmp); other = work/'other-test.keystore'
        keytool = shutil.which('keytool') or str(Path(os.environ['JAVA_HOME'])/'bin'/('keytool.exe' if os.name=='nt' else 'keytool'))
        run(keytool, '-genkeypair','-keystore',other,'-storepass','android','-keypass','android','-alias','androiddebugkey','-keyalg','RSA','-keysize','2048','-validity','1','-dname','CN=Synthetic Wrong Signer')
        # ELF headers intentionally contain no executable code. These APKs test
        # validation/rejection only; they must never be installed as an update.
        for name, package, version, machine, key, delta_code, debuggable in (
            ('valid', 'studio.folio.app',  '999.1.1',183,debug,0,'false'),
            ('wrong-package','studio.folio.testother','999.1.1',183,debug,0,'false'),
            ('wrong-signer','studio.folio.app','999.1.1',183,other,0,'false'),
            ('wrong-version','studio.folio.app','999.1.2',183,debug,0,'false'),
            ('wrong-abi','studio.folio.app','999.1.1',62,debug,0,'false'),
            ('wrong-code','studio.folio.app','999.1.1',183,debug,1,'false'),
            ('debuggable','studio.folio.app','999.1.1',183,debug,0,'true'),
        ):
            manifest=work/'AndroidManifest.xml'; unsigned=work/(name+'-unsigned.apk'); output=target/(name+'.apk')
            manifest.write_text(f'<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{package}" android:versionCode="{args.version_code+delta_code}" android:versionName="{version}"><uses-sdk android:minSdkVersion="28" android:targetSdkVersion="35"/><application android:hasCode="false" android:debuggable="{debuggable}" android:label="Synthetic updater fixture"/></manifest>', encoding='utf-8')
            run(executable(tool,'aapt2'),'link','-I',platform/'android.jar','--manifest',manifest,'-o',unsigned)
            with zipfile.ZipFile(unsigned,'a',compression=zipfile.ZIP_DEFLATED) as z:
                elf=bytearray(20); elf[:6]=b'\x7fELF\x02\x01'; elf[18]=machine
                for lib in ('libapp.so','libflutter.so','libtinyasr.so'):
                    z.writestr('lib/arm64-v8a/'+lib,elf)
            run(executable(tool,'apksigner'),'sign','--ks',key,'--ks-key-alias','androiddebugkey','--ks-pass','pass:android','--key-pass','pass:android','--out',output,unsigned)
            run(executable(tool,'apksigner'),'verify',output)
    print('Generated seven signed, non-executable synthetic APK fixtures.')

if __name__=='__main__': main()
