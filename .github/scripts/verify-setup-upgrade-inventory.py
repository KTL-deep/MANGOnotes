#!/usr/bin/env python3
"""Read-only validation of a versioned Setup after a disposable CI install.

The external inventory comes from the actual candidate package build. Legacy
root files are deliberately not enumerated as managed payload; the release
must preserve them. Every nested immutable payload file is checked exactly.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import stat

REPO = 'KTL-deep/MANGOnotes'
INVENTORY = 'MANGOnotes-setup-package-manifest-v1.json'
ROOT_FILES = {'MANGOnotes.exe', 'MANGOnotes-taskbar-outline-v1.ico'}
TAG = re.compile(r'v(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def reparse(path: Path) -> bool:
    info = path.lstat()
    return path.is_symlink() or bool(getattr(info, 'st_file_attributes', 0) &
                                     getattr(stat, 'FILE_ATTRIBUTE_REPARSE_POINT', 0x400))


def strict_json(raw: bytes):
    def pairs(items):
        value = {}
        for key, item in items:
            require(key not in value, 'Duplicate inventory JSON field')
            value[key] = item
        return value
    return json.loads(raw.decode('utf-8'), object_pairs_hook=pairs)


def digest(path: Path):
    h, length = hashlib.sha256(), 0
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
            length += len(chunk)
    return length, h.hexdigest()


def validate(payload: Path, external: Path, expected_tag: str) -> int:
    require(TAG.fullmatch(expected_tag) is not None, 'Invalid expected version tag')
    require(payload.is_dir() and not reparse(payload), 'Unsafe active payload')
    require(payload.name == expected_tag and payload.parent.name == 'versions',
            'Payload is not the expected versioned layout')
    root = payload.parent.parent
    require(not reparse(root) and not reparse(payload.parent), 'Unsafe Setup layout')
    require(external.is_file() and not reparse(external) and external.stat().st_size <= 1024 * 1024,
            'Invalid external candidate inventory')
    raw = external.read_bytes()
    embedded = payload / INVENTORY
    require(embedded.is_file() and not reparse(embedded) and embedded.read_bytes() == raw,
            'Embedded inventory does not equal external candidate inventory')
    data = strict_json(raw)
    require(isinstance(data, dict) and set(data) == {'schemaVersion','repo','tag','keyId','databaseSchema','platform','files'},
            'Unexpected inventory schema')
    require(type(data['schemaVersion']) is int and data['schemaVersion'] == 1 and
            data['repo'] == REPO and data['tag'] == expected_tag and data['platform'] == 'windows-setup' and
            type(data['databaseSchema']) is int and 1 <= data['databaseSchema'] <= 1000000 and
            isinstance(data['keyId'], str) and data['keyId'], 'Setup inventory identity mismatch')
    records = data['files']
    require(isinstance(records, list) and 1 <= len(records) <= 20000, 'Invalid inventory count')
    seen, seen_folded = set(), set()
    prefix = f'versions/{expected_tag}/'
    for record in records:
        require(isinstance(record, dict) and set(record) == {'path','size','sha256'}, 'Invalid inventory record')
        rel = record['path']
        require(isinstance(rel, str) and '\\' not in rel and ':' not in rel and '\x00' not in rel and
                rel not in ('', '.') and not rel.startswith('/') and
                all(part not in ('', '.', '..') for part in rel.split('/')) and
                str(PurePosixPath(rel)) == rel, 'Unsafe inventory path')
        require(rel in ROOT_FILES or rel.startswith(prefix), 'Unexpected managed root path')
        require(rel != prefix + INVENTORY, 'Inventory cannot include itself')
        require(rel not in seen and rel.casefold() not in seen_folded, 'Duplicate/case-colliding path')
        seen.add(rel)
        seen_folded.add(rel.casefold())
        require(type(record['size']) is int and record['size'] >= 0 and
                isinstance(record['sha256'], str) and re.fullmatch('[a-f0-9]{64}', record['sha256']),
                'Invalid inventory size/hash')
        file = root
        for segment in rel.split('/'):
            file = file / segment
            require(file.exists() and not reparse(file), 'Missing or unsafe managed path: ' + rel)
        require(file.is_file(), 'Managed path is not a file: ' + rel)
        require(digest(file) == (record['size'], record['sha256']), 'Managed payload mismatch: ' + rel)
    require(ROOT_FILES <= seen, 'Stable selector/sidecar missing from inventory')
    require({prefix + r for r in ('MANGOnotes.exe','MANGOnotes.dll','runtime/dotnet.exe','data/app.so')} <= seen,
            'Required version payload missing from inventory')
    actual = set()
    for file in payload.rglob('*'):
        require(not reparse(file), 'Unsafe nested payload reparse point')
        if file.is_file() and file != embedded:
            actual.add(file.relative_to(root).as_posix())
    require(actual == {rel for rel in seen if rel.startswith(prefix)}, 'Nested Setup payload differs from exact inventory')
    return len(seen)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('payload', type=Path)
    parser.add_argument('external', type=Path)
    parser.add_argument('tag')
    args = parser.parse_args()
    count = validate(args.payload, args.external, args.tag)
    print(f'Exact {args.tag} Setup inventory and all {count} managed file hashes verified')


if __name__ == '__main__':
    main()