#!/usr/bin/env python3
"""Offline regression for single-APK publication and upgrade orchestration."""
from contextlib import redirect_stdout
import io
import importlib.util
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch, call

ROOT=Path(__file__).resolve().parents[2]
SCRIPTS=ROOT / '.github/scripts'
SPEC=importlib.util.spec_from_file_location('signed_upgrade',SCRIPTS/'test-android-production-upgrade.py')
UPGRADE=importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(UPGRADE)


class SingleAndroidRelease(unittest.TestCase):
    def test_release_files_are_single_and_baselines_retained(self):
        workflow=(ROOT/'.github/workflows/release.yml').read_text(encoding='utf-8')
        build=workflow.split('  build-android:',1)[1].split('  build-windows:',1)[0]
        publish=workflow.split('  release:',1)[1]
        self.assertNotIn('Android-Voice-APK',workflow)
        self.assertNotIn('Mango-Voice-Android-arm64-v8a.apk',build)
        self.assertNotIn('Mango-Voice-Android-arm64-v8a.apk',publish)
        self.assertEqual(workflow.count('Mango-Voice-Android-arm64-v8a.apk'),1)
        self.assertIn('gh release download v1.11.0',workflow)
        self.assertIn('old/voice-1.11.0.apk',workflow)
        self.assertIn('old/standard-1.11.0.apk',workflow)
        self.assertIn('old/latest.apk',workflow)
        files=publish.split('files=(',1)[1].split(')',1)[0]
        self.assertEqual(len([s for s in files.splitlines() if s.strip()]),4)
        self.assertEqual(files.count('.apk'),1)
        self.assertIn('MANGOnotes-Windows-x64-Setup.exe',files)
        self.assertIn('MANGOnotes-Windows-x64-portable.zip',files)
        self.assertIn('MANGOnotes-corresponding-source.zip',files)
        self.assertIn("find artifacts -type f -name '*.apk' | wc -l",publish)
        self.assertIn('test "$(git rev-parse HEAD)" = "$GITHUB_SHA"',publish)
        self.assertIn('verify-release-source.py',publish)
        self.assertIn('verify-android-editions.py',publish)
        self.assertIn('--abi arm64-v8a --release --production',publish)

    def test_three_in_place_install_paths(self):
        args=['test','latest.apk','old-standard.apk','old-voice.apk','candidate.apk']
        def adb(*a,**kw):
            return {('get-serialno',):'emulator-5554',
                    ('shell','getprop','ro.kernel.qemu'):'1',
                    ('shell','getprop','ro.product.cpu.abilist'):'x86_64,arm64-v8a'}.get(a,'')
        with patch.object(sys,'argv',args), patch.dict(os.environ,{'GITHUB_ACTIONS':'true','MANGO_PREVIOUS_VERSION':'1.12.1'}), patch.object(UPGRADE,'adb',side_effect=adb) as commands, patch.object(UPGRADE,'app_present',return_value=False), patch.object(UPGRADE,'verify_signer',return_value='1.12.2') as verify, patch.object(UPGRADE,'launch'), patch.object(UPGRADE,'add_note') as add, patch.object(UPGRADE,'verify_note') as check:
            with redirect_stdout(io.StringIO()):
                UPGRADE.main()
        self.assertEqual(verify.call_args_list,[
            call(Path('candidate.apk'),Path('latest.apk'),'1.12.1'),
            call(Path('candidate.apk'),Path('old-standard.apk'),'1.11.0'),
            call(Path('candidate.apk'),Path('old-voice.apk'),'1.11.0')])
        self.assertEqual(add.call_args_list,check.call_args_list)
        self.assertEqual(len(check.call_args_list),3)
        installs=[c for c in commands.call_args_list if c.args[0]=='install']
        self.assertEqual(installs,[call('install',Path('latest.apk')),call('install','-r',Path('candidate.apk')),
                                   call('install',Path('old-standard.apk')),call('install','-r',Path('candidate.apk')),
                                   call('install',Path('old-voice.apk')),call('install','-r',Path('candidate.apk'))])

if __name__=='__main__':unittest.main()
