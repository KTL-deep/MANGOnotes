#!/usr/bin/env python3
"""Synthetic 1.11 Windows profiles for archival upgrade tests (no real accounts)."""
from __future__ import annotations

import argparse
import base64
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3

from upgrade_fixture import (BODY, FILE, FILE64, NOTE_ID, TITLE, access,
                             legacy_settings, TAG_COLOR_KEY)

ACCOUNT = 'synthetic-archive-account'
EMAIL = 'synthetic@example.invalid'
ROOT = 'synthetic-archive-root'
FOLDER = 'synthetic-archive-folder'
FOLDER_NAME = 'Synthetic archive folder'
AUTH = '.google-drive-auth.enc'
SCOPE = hashlib.sha256(ACCOUNT.encode()).hexdigest()
BASELINE_SCOPE = hashlib.sha256(json.dumps([ACCOUNT, ROOT], separators=(',', ':')).encode()).hexdigest()
DRIVE_SETTINGS = {
    'googleDriveAccountId': ACCOUNT,
    'googleDriveAccountEmail': EMAIL,
    'googleDriveFolderId': ROOT,
    'googleDriveHasHistory': 'true',
    'googleDriveSyncOnStartup': 'true',
    'googleDriveSyncOnEdit': 'true',
    'driveRoot:' + SCOPE: ROOT,
    'driveV1:' + BASELINE_SCOPE: json.dumps({'n:' + NOTE_ID: 'b' * 64}, separators=(',', ':')),
    'driveTagVersion:' + hashlib.sha256(b'#upgrade').hexdigest(): '1735689600000',
}
SCENARIOS = ('webdav-only', 'google-only', 'google-with-webdav',
             'webdav-with-google-history', 'local-with-google-history', 'google-pending')


def settings_for(scenario, cipher):
    values = {TAG_COLOR_KEY: 'sage'}
    if scenario in ('webdav-only', 'google-with-webdav', 'webdav-with-google-history'):
        values.update(legacy_settings(cipher, True))
    if scenario != 'webdav-only':
        values.update(DRIVE_SETTINGS)
    if scenario == 'google-pending':
        values['syncProvider'] = 'none'
        values['syncProviderChoicePending'] = 'true'
    elif scenario.startswith('google'):
        values['syncProvider'] = 'googleDrive'
    elif scenario.startswith('webdav'):
        values['syncProvider'] = 'webdav'
    else:
        values['syncProvider'] = 'none'
    return values


def expected_provider(scenario):
    return ('none', True) if scenario.startswith('google') else (
        ('webdav', False) if scenario.startswith('webdav') else ('none', False))


def seed(database, scenario, cipher, drive_cipher):
    if not cipher or not drive_cipher or cipher == drive_cipher:
        raise ValueError('Two distinct synthetic DPAPI ciphers are required')
    note = {
        'id': NOTE_ID, 'folder': FOLDER, 'title': TITLE, 'tags': '#upgrade',
        'pinned': False, 'locked': False, 'cipher': '', 'purged': False,
        'created': 1735689600000, 'updated': 1735689600000, 'deleted': None,
        'blocks': [
            {'id': 'qa-text', 'type': 'text', 'text': BODY, 'marks': []},
            {'id': 'qa-file', 'type': 'file', 'name': 'upgrade-fixture.txt', 'data': FILE64},
        ],
    }
    folder = {'id': FOLDER, 'name': FOLDER_NAME, 'order': 15}
    with closing(access(database)) as db:
        if db.execute('SELECT 1 FROM records WHERE id=?', (NOTE_ID,)).fetchone():
            raise ValueError('Fixture already present')
        db.execute('INSERT INTO records (id,kind,payload) VALUES (?,?,?)',
                   (FOLDER, 'folder', json.dumps(folder)))
        db.execute('INSERT INTO records (id,kind,payload) VALUES (?,?,?)',
                   (NOTE_ID, 'note', json.dumps(note)))
        # The previous actual app created the database. Ensure no configured
        # provider existed before synthetic seeding.
        for key in ('webDavUrl', 'googleDriveAccountId', 'googleDriveFolderId'):
            row = db.execute('SELECT value FROM settings WHERE id=?', (key,)).fetchone()
            if row and row[0]:
                raise ValueError('Refusing to seed a configured profile')
        db.executemany('INSERT OR REPLACE INTO settings (id,value) VALUES (?,?)',
                       settings_for(scenario, cipher).items())
        db.commit()
        db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchall()
        db.execute('PRAGMA journal_mode=DELETE').fetchall()
    if scenario != 'webdav-only':
        (database.parent / AUTH).write_text(drive_cipher, encoding='utf-8')


def state_ready(database, scenario):
    try:
        provider, pending = expected_provider(scenario)
        with closing(access(database)) as db:
            actual = db.execute("SELECT value FROM settings WHERE id='syncProvider'").fetchone()
            choice = db.execute("SELECT value FROM settings WHERE id='syncProviderChoicePending'").fetchone()
        return actual == (provider,) and (choice == ('true',) if pending else choice in (None, ('false',)))
    except sqlite3.Error:
        return False


def check(database, scenario, cipher, drive_cipher):
    expected = settings_for(scenario, cipher)
    expected.pop('syncProvider')
    expected.pop('syncProviderChoicePending', None)
    if not state_ready(database, scenario):
        raise ValueError('Archived provider did not persist the expected offline/active state')
    with closing(access(database)) as db:
        for key, value in expected.items():
            row = db.execute('SELECT value FROM settings WHERE id=?', (key,)).fetchone()
            if row != (value,):
                raise ValueError('Stored setting changed: ' + ('credential' if key == 'webDavPassCipher' else key))
        if scenario == 'webdav-only':
            row = db.execute("SELECT value FROM settings WHERE id='googleDriveAccountId' AND value<>''").fetchone()
            if row:
                raise ValueError('Pure WebDAV profile acquired a Google account')
        if scenario not in ('webdav-only', 'google-with-webdav', 'webdav-with-google-history'):
            row = db.execute("SELECT value FROM settings WHERE id='webDavUrl' AND value<>''").fetchone()
            if row:
                raise ValueError('Unconfigured WebDAV acquired a cloud endpoint')
        folder = db.execute("SELECT payload FROM records WHERE kind='folder' AND id=?", (FOLDER,)).fetchone()
        row = db.execute("SELECT payload FROM records WHERE kind='note' AND id=?", (NOTE_ID,)).fetchone()
        if db.execute('PRAGMA integrity_check').fetchone() != ('ok',):
            raise ValueError('Database integrity failed')
    if not folder or json.loads(folder[0]).get('name') != FOLDER_NAME:
        raise ValueError('Custom folder lost')
    if not row:
        raise ValueError('Local note lost')
    note = json.loads(row[0])
    if note['folder'] != FOLDER or note['title'] != TITLE or note['tags'] != '#upgrade':
        raise ValueError('Note folder/title/tags changed')
    if not any(b['type'] == 'text' and b.get('text') == BODY for b in note['blocks']):
        raise ValueError('Note text changed')
    attachments = [b for b in note['blocks'] if b['type'] == 'file' and b['name'] == 'upgrade-fixture.txt']
    if len(attachments) != 1:
        raise ValueError('Attachment lost or duplicated')
    block = attachments[0]
    if block.get('data'):
        content = base64.b64decode(block['data'], validate=True)
    else:
        path = Path(block.get('relPath') or '')
        if len(path.parts) != 2 or path.parts[0] != 'attachments':
            raise ValueError('Unexpected managed attachment path')
        content = (database.parent / path).read_bytes()
    if content != FILE:
        raise ValueError('Attachment contents changed')
    token = database.parent / AUTH
    if scenario == 'webdav-only':
        if token.exists():
            raise ValueError('No Drive auth file should be created')
    elif not token.is_file() or token.read_bytes() != drive_cipher.encode():
        raise ValueError('Archived Drive auth bytes changed or removed')
    print(scenario + ': provider state, note/folder/attachment, encrypted settings and histories preserved')


def verify_binary(home: Path):
    # Stronger than a source-only check: inspect delivered Windows AOT and host.
    # An archived implementation may contain the words "Google Drive" or a
    # preference key. Actual OAuth endpoints and client IDs must be absent.
    required = ('tinyasr.dll', 'licenses/TinyASR-GPLv3.txt',
                'licenses/Mango-MIT.txt', 'licenses/Silero-VAD-MIT.txt',
                'licenses/dart-sky_engine/LICENSE', 'licenses/source-provenance.txt')
    for rel in required:
        p = home / rel
        if not p.is_file() or p.stat().st_size == 0:
            raise ValueError('Required TinyASR distribution file missing: ' + rel)
    markers = ('accounts.google.com/o/oauth2', 'oauth2.googleapis.com/token',
               'oauth2.googleapis.com/revoke', 'www.googleapis.com/auth/drive.file',
               '.apps.googleusercontent.com', 'MANGO_GOOGLE_DESKTOP_CLIENT_SECRET',
               'googleDriveAuthorize', 'googleDriveAvailability', 'googleDriveInvalidate',
               'https://www.googleapis.com/drive/v3', 'https://www.googleapis.com/upload/drive/v3')
    for rel in ('data/app.so', 'MANGOnotes.dll'):
        blob = (home / rel).read_bytes()
        for marker in markers:
            if marker.encode() in blob or marker.encode('utf-16le') in blob:
                raise ValueError('Active Google OAuth marker found in packaged ' + rel)
    print('Packaged AOT and native host have no active Google OAuth endpoint/client markers; TinyASR and notices present')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('seed', 'ready', 'check', 'binary'))
    parser.add_argument('path', type=Path)
    parser.add_argument('--scenario', choices=SCENARIOS)
    parser.add_argument('--webdav-cipher')
    parser.add_argument('--drive-cipher')
    args = parser.parse_args()
    if args.action == 'binary':
        verify_binary(args.path)
    elif not args.scenario:
        parser.error('A scenario is required')
    elif args.action == 'ready':
        raise SystemExit(0 if state_ready(args.path, args.scenario) else 1)
    elif not args.webdav_cipher or not args.drive_cipher:
        parser.error('Synthetic DPAPI ciphers are required')
    elif args.action == 'seed':
        seed(args.path, args.scenario, args.webdav_cipher, args.drive_cipher)
    else:
        check(args.path, args.scenario, args.webdav_cipher, args.drive_cipher)


if __name__ == '__main__':
    main()
