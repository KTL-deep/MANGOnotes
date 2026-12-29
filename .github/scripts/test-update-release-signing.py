#!/usr/bin/env python3
"""Synthetic signing/inventory regression. Never uses the production key."""
import base64
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

SPEC = importlib.util.spec_from_file_location('sign_update', Path(__file__).with_name('sign-update-release.py'))
S = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(S)


class SignedMetadata(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.keys = tempfile.TemporaryDirectory(prefix='mango-synthetic-key-')
        root = Path(cls.keys.name)
        cls.key = root / 'private.pem'
        cls.anchor = root / 'publisher.pem'
        S.openssl(['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:3072', '-out', cls.key])
        cls.anchor.write_bytes(S.openssl(['pkey', '-in', cls.key, '-pubout']))
        cls.der, cls.kid = S.public_anchor(cls.anchor)
        cls.version = ('v1.12.7', 55, 2)

    @classmethod
    def tearDownClass(cls):
        cls.keys.cleanup()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='mango-sign-fixture-')
        self.root = Path(self.tmp.name)
        self.pkg = self.root / 'MANGOnotes-Windows'
        self.pkg.mkdir()
        (self.pkg / 'MANGOnotes.exe').write_bytes(b'test binary')
        (self.pkg / 'portable.mode').write_bytes(b'')
        (self.pkg / 'runtime').mkdir()
        (self.pkg / 'runtime' / 'runtime.dll').write_bytes(b'test runtime')
        (self.pkg / 'data').mkdir()
        for name in S.SETUP_REQUIRED:
            req=self.pkg / name
            if not req.exists(): req.write_bytes(name.encode())
        self.raw = S.build_inventory(self.pkg, self.version[0], self.version[2], self.kid)
        (self.pkg / S.PACKAGE).write_bytes(self.raw)
        self.setup_inventory_raw=S.build_setup_inventory(self.pkg,self.version[0],self.version[2],self.kid)
        setup_input=self.root / 'setup-input'; setup_input.mkdir()
        self.setup_inventory=setup_input / S.SETUP_INVENTORY_ASSET
        self.setup_inventory.write_bytes(self.setup_inventory_raw)
        self.portable = self.root / S.ASSETS['windows-portable']
        self.apk = self.root / S.ASSETS['android-arm64']
        self.setup = self.root / S.ASSETS['windows-setup']
        self.apk.write_bytes(b'synthetic APK placeholder')
        self.setup.write_bytes(b'synthetic Setup placeholder')
        self.make_zip()

    def tearDown(self):
        self.tmp.cleanup()

    def make_zip(self):
        with zipfile.ZipFile(self.portable, 'w', compression=zipfile.ZIP_DEFLATED) as z:
            for path in self.pkg.rglob('*'):
                if path.is_file():
                    z.write(path, S.PREFIX + path.relative_to(self.pkg).as_posix())

    def sign(self):
        with patch.dict(os.environ, {'MANGO_UPDATE_SIGNING_KEY': self.key.read_text(encoding='ascii')}):
            S.sign_release(self.anchor, self.apk, self.setup,self.portable,self.setup_inventory,self.root,'a'*40, self.version)

    def test_exact_package_and_release_signature(self):
        self.sign()
        data = (self.root / S.MANIFEST).read_bytes()
        signature = (self.root / S.SIGNATURE).read_bytes()
        S.verify_bytes(data, signature, self.anchor)
        p, sig = S.verify_inventory_archive(self.portable, self.version[0], self.version[2], self.kid, True)
        self.assertEqual(p,self.raw)
        S.verify_bytes(p,sig,self.anchor)
        m = S.strict_json(data)
        self.assertEqual(m['keyId'], 'rsa3072-' + S.sha(self.der)[:16])
        self.assertEqual(m['tag'], self.version[0])
        self.assertEqual(m['androidVersionCode'],55)
        for item in m['assets']:
            self.assertEqual(S.digest_file(self.root / item['name']), (item['size'],item['sha256']))
            if item['platform'] == 'windows-portable':
                self.assertEqual(item['packageManifestSha256'], S.sha(self.raw))
            if item['platform'] == 'windows-setup':
                self.assertEqual(item['packageManifestSha256'], S.sha(self.setup_inventory_raw))
        self.assertEqual((self.root/S.SETUP_INVENTORY_ASSET).read_bytes(),self.setup_inventory_raw)
        with self.assertRaises(ValueError):
            S.verify_bytes(data+b' ',signature,self.anchor)
        with self.assertRaises(ValueError):
            S.verify_bytes(data,base64.b64encode(b'0'*384),self.anchor)
        with self.assertRaises(ValueError):
            self.sign()

    def test_changed_binary_and_added_unknown_file_are_refused(self):
        (self.pkg / 'MANGOnotes.exe').write_bytes(b'tampered binary')
        self.make_zip()
        with self.assertRaises(ValueError):
            self.sign()
        self.assertFalse((self.root/S.MANIFEST).exists())
        (self.pkg / 'MANGOnotes.exe').write_bytes(b'test binary')
        (self.pkg / 'extra.dll').write_bytes(b'unknown')
        self.make_zip()
        with self.assertRaises(ValueError):
            self.sign()

    def test_absent_wrong_key_and_wrong_version(self):
        with patch.dict(os.environ, {'MANGO_UPDATE_SIGNING_KEY': ''}):
            with self.assertRaises(ValueError):
                S.sign_release(self.anchor,self.apk,self.setup,self.portable,self.setup_inventory,self.root,'a'*40,self.version)
        wrong = self.root / 'wrong.pem'
        S.openssl(['genpkey','-algorithm','RSA','-pkeyopt','rsa_keygen_bits:3072','-out',wrong])
        with patch.dict(os.environ, {'MANGO_UPDATE_SIGNING_KEY':wrong.read_text(encoding='ascii')}):
            with self.assertRaises(ValueError):
                S.sign_release(self.anchor,self.apk,self.setup,self.portable,self.setup_inventory,self.root,'a'*40,self.version)
        with self.assertRaises(ValueError):
            S.verify_inventory_archive(self.portable,'v1.12.8',2,self.kid,False)
        with self.assertRaises(ValueError):
            S.verify_inventory_archive(self.portable,'v1.12.7',3,self.kid,False)

    def test_windows_unsafe_and_duplicate_paths(self):
        for bad in ('../foo','a/../b','foo\\bar','C:/x','x/aux.txt','abc.','x/portable-data/a','x/folio.sqlite','/x'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                S.safe_path(bad)
        with zipfile.ZipFile(self.portable, 'a') as z:
            z.writestr(S.PREFIX+'mangonotes.EXE', b'duplicate')
        with self.assertRaises(ValueError):
            S.verify_inventory_archive(self.portable,self.version[0],2,self.kid,False)

    def test_raw_backslash_zip_names_rejected_on_every_host(self):
        # Modify equal-length local and central names of an otherwise valid ZIP.
        # On Windows zipfile presents a normalized filename, but orig_filename
        # preserves the raw backslash. This reproduces the Linux signing failure.
        canonical = self.portable.read_bytes()
        original = b'MANGOnotes-Windows/'
        aliased = b'MANGOnotes-Windows\\'
        self.assertGreater(canonical.count(original), 0)
        self.portable.write_bytes(canonical.replace(original, aliased))
        with zipfile.ZipFile(self.portable) as z:
            self.assertTrue(any('\\' in i.orig_filename for i in z.infolist()))
        with self.assertRaisesRegex(ValueError, 'Noncanonical raw ZIP entry path'):
            S.verify_inventory_archive(self.portable,self.version[0],2,self.kid,False)
        self.portable.write_bytes(canonical)
        with zipfile.ZipFile(self.portable) as z:
            self.assertTrue(all(i.orig_filename == i.filename and '\\' not in i.orig_filename for i in z.infolist()))
        verified, signature = S.verify_inventory_archive(self.portable,self.version[0],2,self.kid,False)
        self.assertEqual(verified,self.raw)
        self.assertIsNone(signature)
    def test_setup_inventory_rejects_root_payload_mismatch_and_uncontrolled_files(self):
        base=S.strict_json(self.setup_inventory_raw)
        self.assertEqual(base['platform'],'windows-setup')
        base['files'][0]['sha256']='0'*64
        with self.assertRaises(ValueError):
            S.verify_setup_inventory(S.canonical_json(base),self.version[0],2,self.kid)
        base=S.strict_json(self.setup_inventory_raw)
        base['files'].append({'path':'user-unknown.txt','size':1,'sha256':'a'*64})
        with self.assertRaises(ValueError):
            S.verify_setup_inventory(S.canonical_json(base),self.version[0],2,self.kid)
        self.setup_inventory.write_bytes(S.canonical_json(base))
        with self.assertRaises(ValueError): self.sign()
        self.assertFalse((self.root/S.MANIFEST).exists())

    def test_duplicate_json_rejected(self):
        with self.assertRaises(ValueError):
            S.strict_json(b'{"keyId":"a","keyId":"b"}')


if __name__ == '__main__':
    unittest.main()
