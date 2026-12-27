#!/usr/bin/env python3
"""Verify the separate signed OAuth QA application; never used for releases."""
import argparse
import os
from pathlib import Path
import re
import runpy
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("apk", type=Path)
parser.add_argument("--version", required=True)
parser.add_argument("--version-code", type=int, required=True)
args = parser.parse_args()
cert = runpy.run_path(str(Path(__file__).with_name("verify-release-apk.py")))["PRODUCTION_CERT"]
sdk = os.getenv("ANDROID_SDK_ROOT") or os.getenv("ANDROID_HOME")
if not sdk:
    raise SystemExit("Android SDK not found")
tools = Path(sdk) / "build-tools" / "35.0.0"

def invoke(tool, *values):
    return subprocess.check_output([str(tools / tool), *values], text=True)

signature = invoke("apksigner", "verify", "--verbose", "--print-certs", str(args.apk))
signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})\s*$",
                     signature, re.MULTILINE | re.IGNORECASE)
if len(signers) != 1 or signers[0].lower() != cert:
    raise SystemExit("QA APK must match the registered production signing certificate")
badging = invoke("aapt", "dump", "badging", str(args.apk))
package = re.search(r"^package: name='([^']+)' versionCode='([0-9]+)' versionName='([^']+)'",
                    badging, re.MULTILINE)
if not package or package.group(1) != "studio.folio.app.qa" or package.group(3) != args.version or int(package.group(2)) != args.version_code:
    raise SystemExit("Expected separate QA package and requested version")
if not re.search(r"^application-label:'MANGOnotes Test'$", badging, re.MULTILINE):
    raise SystemExit("QA APK must be visibly labelled MANGOnotes Test")
if not re.search(r"^native-code:\s*'arm64-v8a'\s*$", badging, re.MULTILINE):
    raise SystemExit("Expected ARM64-only QA APK")
manifest = invoke("aapt", "dump", "xmltree", str(args.apk), "AndroidManifest.xml")
if "studio.folio.app.qa.preview" not in manifest or '"studio.folio.app.preview"' in manifest:
    raise SystemExit("QA preview provider must have its own authority")
if any(name in manifest for name in (
    "QuickNoteWidgetProvider", "PinnedNoteWidgetProvider", "ChecklistWidgetProvider",
    "QuickNoteTileService", "WidgetConfigActivity",
)):
    raise SystemExit("QA package must not register the normal application's widget/shortcut components")
if "android.permission.RECORD_AUDIO" not in manifest:
    raise SystemExit("QA candidate must allow microphone test")
print(f"Verified separate signed QA APK {package.group(1)} {package.group(3)} ({package.group(2)})")
