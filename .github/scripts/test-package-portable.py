#!/usr/bin/env python3
"""Raw Portable ZIP path contract; runs identically on Windows and Linux."""
import importlib.util
import os
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile

SPEC = importlib.util.spec_from_file_location('portable_writer', Path(__file__).with_name('package-portable.py'))
P = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(P)
S = P.signer


def raw_names(path):
    data = path.read_bytes()
    end = data.rfind(b'PK\x05\x06')
    assert end >= 0
    count, offset = struct.unpack_from('<HxxxxI', data, end + 10)
    names = []
    for _ in range(count):
        assert data[offset:offset+4] == b'PK\x01\x02'
        size, extra, comment = struct.unpack_from('<HHH', data, offset + 28)
        name = data[offset+46:offset+46+size]
        local = struct.unpack_from('<I', data, offset + 42)[0]
        assert data[local:local+4] == b'PK\x03\x04'
        local_size = struct.unpack_from('<H', data, local + 26)[0]
        assert data[local+30:local+30+local_size] == name
        names.append(name)
        offset += 46 + size + extra + comment
    return names


class PortableArchive(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='mango-portable-zip-test-')
        self.root = Path(self.tmp.name)
        self.pkg = self.root / 'MANGOnotes-Windows'
        self.pkg.mkdir()
        (self.pkg / 'runtime').mkdir()
        (self.pkg / 'empty').mkdir()
        (self.pkg / 'MANGOnotes.exe').write_bytes(b'test launcher')
        (self.pkg / 'portable.mode').write_bytes(b'')
        (self.pkg / 'runtime' / 'dotnet.exe').write_bytes(b'test runtime')
        (self.pkg / 'Read me.txt').write_bytes('Синтетический файл'.encode())
        (self.pkg / '.hidden').write_bytes(b'inventory-covered hidden file')
        self.tag, self.schema, self.kid = 'v1.12.7', 2, 'rsa3072-' + 'a'*16
        self.raw = S.build_inventory(self.pkg, self.tag, self.schema, self.kid)
        (self.pkg / S.PACKAGE).write_bytes(self.raw)
        self.out = self.root / 'portable.zip'

    def tearDown(self):
        self.tmp.cleanup()

    def test_exact_raw_local_and_central_names_inventory_and_reproducibility(self):
        P.create_archive(self.pkg, self.out, True)
        raw = raw_names(self.out)
        self.assertIn(b'MANGOnotes-Windows/', raw)
        self.assertIn(b'MANGOnotes-Windows/empty/', raw)
        self.assertIn(b'MANGOnotes-Windows/runtime/dotnet.exe', raw)
        self.assertIn(b'MANGOnotes-Windows/.hidden', raw)
        self.assertTrue(all(b'\\' not in n and n.startswith(b'MANGOnotes-Windows/') for n in raw))
        self.assertEqual(S.verify_inventory_archive(self.out, self.tag, self.schema, self.kid, False), (self.raw, None))
        with zipfile.ZipFile(self.out) as archive:
            self.assertEqual(archive.read(S.PREFIX + S.PACKAGE), self.raw)
            self.assertEqual(archive.read(S.PREFIX + 'Read me.txt'), (self.pkg / 'Read me.txt').read_bytes())
        second = self.root / 'portable-second.zip'
        P.create_archive(self.pkg, second, True)
        self.assertEqual(self.out.read_bytes(), second.read_bytes())

    def test_unmanaged_and_changed_file_refused_without_replacing_existing_output(self):
        P.create_archive(self.pkg, self.out, True)
        prior = self.out.read_bytes()
        added = self.pkg / 'unmanaged.txt'
        added.write_bytes(b'not in inventory')
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        self.assertEqual(self.out.read_bytes(), prior)
        added.unlink()
        (self.pkg / 'Read me.txt').write_bytes(b'different')
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        self.assertEqual(self.out.read_bytes(), prior)

    def test_hardlink_refused(self):
        os.link(self.pkg / 'Read me.txt', self.pkg / 'hardlink.txt')
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        self.assertFalse(self.out.exists())

    def test_symlink_refused(self):
        try:
            (self.pkg / 'symlink.txt').symlink_to(self.pkg / 'Read me.txt')
        except OSError:
            self.skipTest('Host policy prevents creation of test symlink')
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        self.assertFalse(self.out.exists())

    def test_protected_and_inside_output_refused(self):
        (self.pkg / 'portable-data').mkdir()
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.pkg / 'inside.zip', True)

    def test_required_inventory_and_noncanonical_root_refused(self):
        (self.pkg / S.PACKAGE).unlink()
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out, True)
        wrong = self.root / 'Wrong-root'
        wrong.mkdir()
        with self.assertRaises(ValueError):
            P.create_archive(wrong, self.out)
        P.create_archive(self.pkg, self.out)  # local unsigned dev packaging remains valid
        self.assertIn(b'MANGOnotes-Windows/runtime/dotnet.exe', raw_names(self.out))

    def test_case_alias_refused_when_supported_by_filesystem(self):
        other = self.pkg / 'README.txt'
        first = self.pkg / 'readme.txt'
        first.write_bytes(b'one')
        if other.exists():
            self.skipTest('Case-insensitive host filesystem')
        other.write_bytes(b'two')
        with self.assertRaises(ValueError):
            P.create_archive(self.pkg, self.out)


if __name__ == '__main__':
    unittest.main(verbosity=2)
