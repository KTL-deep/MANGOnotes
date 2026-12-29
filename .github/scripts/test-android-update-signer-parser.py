#!/usr/bin/env python3
"""Strict APK signer parser tests; no key material or APK needed."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('fixtures', Path(__file__).with_name('generate-android-update-fixtures.py'))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
parse = module.parse_signer_digest
A = 'a1' * 32
B = 'b2' * 32

class SignerParserTests(unittest.TestCase):
    def test_build_tools_35_verbose(self):
        self.assertEqual(A, parse(f'Verifies\nNumber of signers: 1\nSigner #1 certificate SHA-256 digest: {A}\nSigner #1 public key SHA-256 digest: {B}\n'))
    def test_whitespace_crlf_and_colon_digest(self):
        digest = ':'.join(["A1"] * 32)
        self.assertEqual(A, parse(f'  Number of signers: 1\r\n  Signer   #1 certificate SHA-256 digest: {digest}  \r\n'))
    def test_source_stamp_is_not_apk_signer(self):
        self.assertEqual(A, parse(f'Number of signers: 1\nSigner #1 certificate SHA-256 digest: {A}\nSource Stamp Signer certificate SHA-256 digest: {B}\n'))
        with self.assertRaises(ValueError):
            parse(f'Number of signers: 1\nSource Stamp Signer certificate SHA-256 digest: {B}\n')
    def test_reject_multiple_missing_and_noncanonical_signers(self):
        for output in (f'Number of signers: 2\nSigner #1 certificate SHA-256 digest: {A}\nSigner #2 certificate SHA-256 digest: {B}',
                       f'Number of signers: 1\nSigner #1 certificate SHA-256 digest: {A}\nSigner #1 certificate SHA-256 digest: {A}',
                       f'Signer #1 certificate SHA-256 digest: {A}',
                       f'Number of signers: 1\nSigner #2 certificate SHA-256 digest: {A}',
                       f'Number of signers: 1\nSigner #1 public key SHA-256 digest: {A}',
                       f'Number of signers: 1\nNumber of signers: 1\nSigner #1 certificate SHA-256 digest: {A}'):
            with self.subTest(output=output), self.assertRaises(ValueError): parse(output)

if __name__ == '__main__': unittest.main()
