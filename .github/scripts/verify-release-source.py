import sys, zipfile
from pathlib import Path
with zipfile.ZipFile(sys.argv[1]) as z:
    if z.comment.decode('ascii') != sys.argv[2]:
        raise SystemExit('Corresponding source does not identify candidate Git SHA')
    required = ['lib/main_voice.dart','lib/ui/voice_transcription.dart','lib/data/tinyasr_engine.dart',
        'lib/data/tinyasr_model.dart','native/tinyasr/Cargo.lock','native/tinyasr/Cargo.toml',
        'native/tinyasr/LICENSE','native/tinyasr/SILERO-LICENSE.txt','native/tinyasr/ORIGIN.md',
        'native/tinyasr/include/tinyasr.h','pubspec.lock','LICENSE','docs/tinyasr.md','build-windows.ps1',
        'build-android.ps1','android/app/build.gradle.kts','.github/scripts/build-tinyasr-android.sh']
    if not any(n.startswith('native/tinyasr/src/') and n.endswith('.rs') for n in z.namelist()):
        raise SystemExit('Missing native source')
    for n in required:
        # Windows checkouts may use CRLF, and the archive stores canonical Git bytes.
        if not z.read(n) or z.read(n).replace(b'\r\n',b'\n') != Path(n).read_bytes().replace(b'\r\n',b'\n'):
            raise SystemExit('Missing or mismatched corresponding source: '+n)
print('Corresponding source manifest verified against checkout')
