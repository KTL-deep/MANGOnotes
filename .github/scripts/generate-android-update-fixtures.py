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


def parse_signer_digest(output):
    # --verbose explicitly reports the APK signer count. Accept documented
    # certificate lines only, never public-key digests or source-stamp signers.
    counts, digests = [], []
    for line in output.splitlines():
        count = re.fullmatch(r'\s*Number\s+of\s+signers\s*:\s*(\d+)\s*', line, re.I)
        digest = re.fullmatch(r'\s*Signer\s+#([1-9]\d*)\s+certificate\s+SHA-256\s+digest\s*:\s*([0-9a-f]{64}|(?:[0-9a-f]{2}:){31}[0-9a-f]{2})\s*', line, re.I)
        if count: counts.append(int(count.group(1)))
        if digest: digests.append((int(digest.group(1)), digest.group(2).replace(':','').lower()))
    if counts != [1] or len(digests) != 1 or digests[0][0] != 1:
        raise ValueError('Expected exactly one verified APK signer and its certificate SHA-256 digest.')
    return digests[0][1]


def signer_digest(tool, apk):
    result = subprocess.run([str(executable(tool,'apksigner')), 'verify', '--verbose', '--print-certs', str(apk)],
                            check=True, capture_output=True, text=True)
    try:
        return parse_signer_digest(result.stdout)
    except ValueError as exc:
        # Public certificate/count diagnostics only, no keys, paths or full logs.
        for line in result.stdout.splitlines():
            if re.match(r'^\s*(?:Number\s+of\s+signers\s*:|(?:APK\s+)?Signer\s+#\d+\s+certificate\s+SHA-256\s+digest\s*:|Source\s+Stamp\s+Signer\s+certificate\s+SHA-256\s+digest\s*:)', line, re.I):
                print(line.strip())
        raise SystemExit(str(exc)) from exc


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--sdk', required=True, type=Path)
    p.add_argument('--output', required=True, type=Path)
    p.add_argument('--signing-report', required=True, type=Path)
    p.add_argument('--app-apk', required=True, type=Path)
    p.add_argument('--version-code', default=1000000, type=int)
    args = p.parse_args()
    sdk = args.sdk.resolve()
    # Keep certificate reporting semantics reproducible across CI SDK images.
    tool = sdk/'build-tools'/'35.0.0'
    if not all(executable(tool,name).is_file() for name in ('aapt','aapt2','apksigner')):
        raise SystemExit('Android build-tools 35.0.0 is required for synthetic QA fixtures.')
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
