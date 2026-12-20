#!/usr/bin/env python3
"""Verify Android artifacts with Google's SDK tools; never reads any private key."""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess

APP_ID = "studio.folio.app"
# Independently verified against the published v1.7.3 and v1.7.4 ARM64 APKs
# with Google build-tools 35.0.0 apksigner (one valid APK v2 signer).
PRODUCTION_CERT = "219c8cfe19159051feabd8f5c3cbadd47f2a9d2adf05b249c74e2071a5e2c859"


def invoke(tool: Path, *args: str) -> str:
    return subprocess.check_output([str(tool), *args], text=True)


def inspect(apk: Path, build_tools: Path, *, production: bool) -> tuple[int, str]:
    signature = invoke(build_tools / "apksigner", "verify", "--verbose", "--print-certs", str(apk))
    signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})\s*$",
                         signature, re.MULTILINE | re.IGNORECASE)
    if len(signers) != 1:
        raise ValueError(f"{apk.name}: expected exactly one signing certificate")
    if production and signers[0].lower() != PRODUCTION_CERT:
        raise ValueError(f"{apk.name}: signing certificate does not match the published release pin")
    badging = invoke(build_tools / "aapt", "dump", "badging", str(apk))
    package = re.search(r"^package: name='([^']+)' versionCode='([0-9]+)' versionName='([^']+)'",
                        badging, re.MULTILINE)
    if not package or package.group(1) != APP_ID:
        raise ValueError(f"{apk.name}: expected package {APP_ID}")
    if not re.search(r"^native-code:\s*'arm64-v8a'\s*$", badging, re.MULTILINE):
        raise ValueError(f"{apk.name}: expected an ARM64-only release APK")
    return int(package.group(2)), package.group(3)


def verify(candidate: Path, build_tools: Path, previous: Path | None, version: str) -> None:
    candidate_code, candidate_version = inspect(candidate, build_tools, production=previous is not None)
    if candidate_version != version:
        raise ValueError(f"APK versionName {candidate_version!r} does not match {version!r}")
    if previous:
        previous_code, previous_version = inspect(previous, build_tools, production=True)
        if candidate_code <= previous_code:
            raise ValueError(f"APK versionCode must increase: {candidate_code} <= {previous_code}")
        print(f"Production Android APK verified: {previous_version} ({previous_code}) -> "
              f"{candidate_version} ({candidate_code}), {APP_ID}, ARM64, pinned signer")
    else:
        print(f"Android build APK verified: {candidate_version} ({candidate_code}), {APP_ID}, ARM64; "
              "published baseline and signer are checked at the production gate")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--previous", type=Path)
    args = parser.parse_args()
    sdk = os.getenv("ANDROID_SDK_ROOT") or os.getenv("ANDROID_HOME")
    if not sdk:
        parser.error("ANDROID_SDK_ROOT or ANDROID_HOME is required")
    tools = Path(sdk) / "build-tools" / "35.0.0"
    try:
        verify(args.candidate, tools, args.previous, args.version)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"APK verification refused: {error}\n")


if __name__ == "__main__":
    main()
