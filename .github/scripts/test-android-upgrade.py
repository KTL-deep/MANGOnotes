#!/usr/bin/env python3
"""Exercise a debug/x86_64 in-place upgrade on a fresh CI emulator only."""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

from upgrade_fixture import DATABASE, FILE, check, ready, seed

APP = "studio.folio.app"
ACTIVITY = f"{APP}/.MainActivity"
TEST_RUNNER = f"{APP}.test/androidx.test.runner.AndroidJUnitRunner"
FIXTURE_CLASS = f"{APP}.LegacyWebDavUpgradeInstrumentedTest"
CIPHER_FILE = "legacy-upgrade-credential.txt"


def adb(*args: str, data: bytes | None = None, required: bool = True):
    result = subprocess.run(["adb", *args], input=data, capture_output=True, timeout=100)
    if required and result.returncode:
        raise RuntimeError(f"adb {' '.join(args)}: {result.stderr.decode(errors='replace')}")
    return result


def launch() -> None:
    result = adb("shell", "am", "start", "-W", "-n", ACTIVITY).stdout.decode(errors="replace")
    if "Status: ok" not in result:
        raise RuntimeError(f"App launch failed: {result}")


def pull(path: str, *, required: bool = True) -> bytes | None:
    result = adb("exec-out", "run-as", APP, "cat", f"files/{path}", required=required)
    return result.stdout if not result.returncode else None


def snapshot(destination: Path) -> Path:
    db = destination / DATABASE
    db.write_bytes(pull(DATABASE))
    wal_path = DATABASE + "-wal"
    if adb("shell", "run-as", APP, "ls", f"files/{wal_path}", required=False).returncode == 0:
        wal = pull(wal_path)
        if wal:
            db.with_name(wal_path).write_bytes(wal)
    return db


def wait_for_initial_database() -> None:
    for _ in range(40):
        # Wait for the app's own native SQLite initialization rather than
        # supplying a database before the first installed version opens.
        if adb("shell", "run-as", APP, "sh", "-c",
               "'test -s files/folio.sqlite'", required=False).returncode == 0:
            time.sleep(2)
            return
        time.sleep(1)
    raise RuntimeError("The Android app did not create its database")


def instrument(method: str, flag: str) -> None:
    result = adb("shell", "am", "instrument", "-w", "-e", "class",
                 f"{FIXTURE_CLASS}#{method}", "-e", flag, "true", TEST_RUNNER)
    # adb may exit 0 even if an instrumentation test fails.
    if b"OK (1 test)" not in result.stdout or b"FAILURES" in result.stdout:
        raise RuntimeError("Legacy WebDAV native credential fixture failed")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("instrumentation", type=Path)
    args = parser.parse_args()
    if os.getenv("GITHUB_ACTIONS") != "true":
        parser.error("this smoke script is for a disposable GitHub Actions emulator")
    serial = adb("get-serialno").stdout.decode().strip()
    if (not re.fullmatch(r"emulator-\d+", serial)
            or adb("shell", "getprop", "ro.kernel.qemu").stdout.strip() != b"1"
            or adb("shell", "getprop", "ro.product.cpu.abi").stdout.strip() != b"x86_64"):
        parser.error("an x86_64 CI emulator is required")
    if b"package:" in adb("shell", "pm", "path", APP, required=False).stdout:
        parser.error("the emulator already contains a MANGOnotes installation")

    with tempfile.TemporaryDirectory() as temp:
        before = Path(temp) / "before"
        after = Path(temp) / "after"
        before.mkdir()
        after.mkdir()
        adb("install", str(args.previous))
        launch()
        wait_for_initial_database()
        adb("shell", "am", "force-stop", APP)
        # Instrument the actual installed previous app with the same debug
        # signer. Its Android Keystore generates the synthetic credential.
        adb("install", "-t", str(args.instrumentation))
        instrument("seedLegacyCredential", "mangoLegacyUpgradeSeed")
        cipher = pull(CIPHER_FILE).decode("utf-8")
        adb("shell", "run-as", APP, "rm", "-f", f"files/{CIPHER_FILE}")
        adb("shell", "am", "force-stop", APP)
        previous_db = snapshot(before)
        if not ready(previous_db):
            raise RuntimeError("the previous app did not initialize its storage")
        seed(previous_db, cipher, True)
        adb("shell", "run-as", APP, "rm", "-f",
            "files/folio.sqlite-wal", "files/folio.sqlite-shm")
        adb("shell", "run-as", APP, "sh", "-c",
            "'cat > files/folio.sqlite'", data=previous_db.read_bytes())
        # -r, not -d or uninstall: Android itself must permit replacement.
        adb("install", "-r", str(args.candidate))
        launch()
        wait_for_initial_database()
        adb("shell", "am", "force-stop", APP)
        upgraded_db = snapshot(after)
        for attachment in check(upgraded_db, cipher, True):
            if pull(attachment) != FILE:
                raise RuntimeError("stored attachment changed after Android upgrade")
        # The candidate's own native decrypt must still accept the
        # credential sealed by the previous installation's Keystore.
        instrument("verifyLegacyCredential", "mangoLegacyUpgradeVerify")
        adb("shell", "am", "force-stop", APP)
        print("Android in-place upgrade retained WebDAV settings, encrypted credential, baseline and notes")


if __name__ == "__main__":
    main()
