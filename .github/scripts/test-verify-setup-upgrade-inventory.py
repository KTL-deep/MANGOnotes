#!/usr/bin/env python3
"""Synthetic, read-only Setup inventory verifier tests; no installer or registry."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location('setup_inventory', Path(__file__).with_name('verify-setup-upgrade-inventory.py'))
M = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(M)


class VersionedInventoryTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mango-setup-inventory-test-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / 'installed'
        self.tag = 'v1.12.7'
        self.payload = self.root / 'versions' / self.tag
        self.external = self.base / 'external.json'
        self.records = []
        for path in sorted(M.ROOT_FILES | {f'versions/{self.tag}/{rel}' for rel in
                           ('MANGOnotes.exe','MANGOnotes.dll','runtime/dotnet.exe','data/app.so')}):
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(path.encode())
            size, sha = M.digest(target)
            self.records.append({'path':path,'size':size,'sha256':sha})
        (self.root / 'unknown-existing.txt').write_text('legacy root file intentionally retained')
        self.write()

    def write(self):
        obj = {'schemaVersion':1,'repo':M.REPO,'tag':self.tag,'platform':'windows-setup',
               'keyId':'synthetic-test-anchor','databaseSchema':4,'files':self.records}
        raw = json.dumps(obj).encode()
        self.external.write_bytes(raw)
        (self.payload / M.INVENTORY).write_bytes(raw)

    def check(self):
        return M.validate(self.payload, self.external, self.tag)

    def test_exact_inventory_ignores_unknown_legacy_root(self):
        self.assertEqual(self.check(), len(self.records))
        self.assertEqual((self.root / 'unknown-existing.txt').read_text(), 'legacy root file intentionally retained')

    def test_nested_tamper_fails(self):
        (self.payload / 'data' / 'app.so').write_bytes(b'tampered')
        with self.assertRaises(ValueError): self.check()

    def test_extra_nested_file_fails(self):
        (self.payload / 'unexpected.bin').write_bytes(b'unexpected')
        with self.assertRaises(ValueError): self.check()

    def test_external_mismatch_fails(self):
        self.external.write_bytes(self.external.read_bytes() + b' ')
        with self.assertRaises(ValueError): self.check()

    def test_traversal_and_duplicate_paths_fail(self):
        for rel in ('../outside', f'versions/{self.tag}/../other', 'mangonotes.exe'):
            self.records.append({'path':rel,'size':0,'sha256':'0'*64})
            self.write()
            with self.assertRaises(ValueError): self.check()
            self.records.pop()


if __name__ == '__main__':
    unittest.main()