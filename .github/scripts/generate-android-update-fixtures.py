#!/usr/bin/env python3
"""Generate *synthetic* APK fixtures for the native updater instrumentation test.
Only Android emulator/debug signing: never accept a production keystore path.
Run after the debug build and pass the actual Gradle speechDebug signing report
and APK. The emulator runner can change HOME/ANDROID_USER_HOME; never guess the
key path or substitute a new signer for the actual APK.
"""
from pathlib import Path
import argparse, os, re, shutil, subprocess, tempfile, zipfile


def run(*args):
    subprocess.run([str(x) for x in args], check=True, stdout=subprocess.DEVNULL)


def executable(root, name):
    return root / (name + ('.bat' if os.name == 'nt' and name == 'apksigner' else '.exe' if os.name == 'nt' else ''))


def reported_debug_key(report):
    # AGP is the authority for the actual signing store. Parse precisely the
    # speechDebug variant; never read the release signing block or its key.
    fields = None
    for line in report.read_text(encoding='utf-8', errors='strict').splitlines():
        if line.startswith('Variant: '):
            if fields is not None: break
            if line.strip() == 'Variant: speechDebug': fields = {}
        elif fields is not None and ': ' in line:
            name, value = line.split(': ', 1)
            if name in ('Config', 'Store', 'Alias'):
                if name in fields: raise SystemExit('Ambiguous speechDebug signing report.')
                fields[name] = value.strip()
    if fields is None or fields.get('Config') != 'debug' or fields.get('Alias', '').lower() != 'androiddebugkey':
        raise SystemExit('Expected speechDebug standard debug signing config and alias.')
    store = Path(fields.get('Store', ''))
    if not store.is_absolute() or store.name.lower() != 'debug.keystore' or not store.is_file():
        raise SystemExit('Actual Gradle speechDebug debug.keystore missing or invalid; refusing substitute signer.')
    return store


def signer_digest(tool, apk):
    result = subprocess.run([str(executable(tool,'apksigner')), 'verify', '--print-certs', str(apk)],
                            check=True, capture_output=True, text=True)
    digests = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$', result.stdout, re.M)
    if len(digests) != 1: raise SystemExit('Expected exactly one verified APK certificate.')
    return digests[0].lower()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--sdk', required=True, type=Path)
    p.add_argument('--output', required=True, type=Path)
    p.add_argument('--signing-report', required=True, type=Path)
    p.add_argument('--app-apk', required=True, type=Path)
    p.add_argument('--version-code', default=1000000, type=int)
    args = p.parse_args()
    sdk = args.sdk.resolve()
    tool = max((x for x in (sdk/'build-tools').iterdir() if re.fullmatch(r'\d+\.\d+\.\d+', x.name) and executable(x,'aapt2').is_file()), key=lambda x: tuple(map(int,x.name.split('.'))))
    platform = max((x for x in (sdk/'platforms').iterdir() if x.name.removeprefix('android-').isdigit()), key=lambda x: int(x.name[8:]))
    if os.environ.get('MANGO_LOCAL_DEBUG_SIGNING') != 'true' or os.environ.get('MANGO_REQUIRE_RELEASE_SIGNING') == 'true':
        raise SystemExit('This fixture generator requires local-only debug signing.')
    debug = reported_debug_key(args.signing_report)
    badging = subprocess.run([str(executable(tool,'aapt')), 'dump', 'badging', str(args.app_apk)],
                             check=True, capture_output=True, text=True).stdout
    if "package: name='studio.folio.app'" not in badging or 'application-debuggable' not in badging:
        raise SystemExit('Expected the actual debuggable studio.folio.app APK.')
    app_digest = signer_digest(tool,args.app_apk)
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
            digest = signer_digest(tool, output)
            if (digest == app_digest) != (name != 'wrong-signer'):
                raise SystemExit('Synthetic fixture signer does not match expected actual debug APK certificate.')
    print('Generated seven signed, non-executable synthetic APK fixtures; exact actual debug APK certificate verified.')

if __name__=='__main__': main()
