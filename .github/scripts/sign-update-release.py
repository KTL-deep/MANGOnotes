#!/usr/bin/env python3
"""Build and sign the exact update metadata. No signing key is written to the repo.

The production key is supplied only by the protected main-only release environment.
Public anchor is part of the reviewed source and compiled into native updaters.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = 'MANGOnotes-package-manifest-v1.json'
PACKAGE_SIG = 'MANGOnotes-package-manifest-v1.sig'
SETUP_INVENTORY = 'MANGOnotes-setup-package-manifest-v1.json'
SETUP_INVENTORY_ASSET = 'MANGOnotes-Windows-x64-Setup-inventory.json'
SETUP_ROOT_FILES = ('MANGOnotes.exe', 'MANGOnotes-taskbar-outline-v1.ico')
SETUP_REQUIRED = (*SETUP_ROOT_FILES, 'MANGOnotes.dll', 'MANGOnotes.deps.json', 'MANGOnotes.runtimeconfig.json', 'runtime/dotnet.exe', 'data/app.so')
MANIFEST = 'MANGOnotes-update-manifest-v1.json'
SIGNATURE = 'MANGOnotes-update-manifest-v1.sig'
REPO = 'KTL-deep/MANGOnotes'
MIN_UPDATER = '1.12.7'
ASSETS = {
    'windows-setup': 'MANGOnotes-Windows-x64-Setup.exe',
    'windows-portable': 'MANGOnotes-Windows-x64-portable.zip',
    'android-arm64': 'MANGOnotes-Android-arm64-v8a.apk',
}
PREFIX = 'MANGOnotes-Windows/'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def openssl(args, data=None):
    program = shutil.which('openssl')
    if not program and os.name == 'nt':
        candidate = Path(os.environ.get('ProgramFiles', 'C:/Program Files')) / 'Git/usr/bin/openssl.exe'
        if candidate.is_file():
            program = str(candidate)
    require(program, 'OpenSSL is required')
    result = subprocess.run([program, *map(str, args)], input=data,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
                            env={k: v for k, v in os.environ.items() if k != 'MANGO_UPDATE_SIGNING_KEY'})
    require(result.returncode == 0, 'OpenSSL operation failed')
    return result.stdout


def sha(data):
    return hashlib.sha256(data).hexdigest()


def digest_stream(stream):
    h, size = hashlib.sha256(), 0
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        h.update(chunk)
        size += len(chunk)
    return size, h.hexdigest()


def digest_file(path):
    with path.open('rb') as stream:
        return digest_stream(stream)


def canonical_json(obj):
    return (json.dumps(obj, ensure_ascii=True, sort_keys=True, separators=(',', ':')) + '\n').encode('utf-8')


def strict_json(data):
    def pairs(items):
        result = {}
        for k, v in items:
            require(k not in result, 'Duplicate JSON property')
            result[k] = v
        return result
    return json.loads(data.decode('utf-8'), object_pairs_hook=pairs)


def source_version():
    text = (ROOT / 'pubspec.yaml').read_text(encoding='utf-8')
    match = re.search(r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$', text, re.M)
    db = re.search(r'static const int currentVersion = (\d+);',
                   (ROOT / 'lib/data/migrations.dart').read_text(encoding='utf-8'))
    require(match and db, 'Source version/schema unavailable')
    version, code, schema = match[1], int(match[2]), int(db[1])
    require(re.fullmatch(r'(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)', version), 'Invalid release version')
    require(1 <= code <= 2147483647 and 1 <= schema <= 1000000, 'Invalid version code/database schema')
    require(tuple(map(int, version.split('.'))) >= tuple(map(int, MIN_UPDATER.split('.'))), 'Updater version too old')
    return 'v' + version, code, schema


def public_anchor(anchor):
    require(anchor.is_file(), 'Pinned publisher public anchor missing')
    der = openssl(['pkey', '-pubin', '-in', anchor, '-outform', 'DER'])
    description = openssl(['pkey', '-pubin', '-in', anchor, '-text', '-noout'])
    require(b'Public-Key: (3072 bit)' in description and b'Modulus:' in description and b'Exponent:' in description, 'Publisher key must be RSA 3072')
    return der, 'rsa3072-' + sha(der)[:16]


def safe_path(path):
    require(path and '\\' not in path and len(path) <= 1024, 'Invalid package path')
    parts = path.split('/')
    require(all(p not in ('', '.', '..') for p in parts), 'Noncanonical package path')
    for p in parts:
        require(not p.endswith(('.', ' ')) and not re.search(r'[<>:"|?*\x00-\x1f]', p), 'Unsafe Windows package path')
        require(not re.fullmatch(r'(?i)(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])', p.split('.')[0]), 'Windows device path')
    low = [p.casefold() for p in parts]
    require(not any(p in ('portable-data', 'folio.sqlite', 'mangonotes-update.pending', 'update-cache', 'update-staging') for p in low), 'User/update state in package inventory')
    return path


def path_is_reparse(path):
    st = path.lstat()
    return path.is_symlink() or bool(getattr(st, 'st_file_attributes', 0) & 0x400)


def build_inventory(directory, tag, schema, key_id):
    require(directory.is_dir() and not path_is_reparse(directory), 'Unsafe package root')
    files, seen = [], set()
    for path in sorted(directory.rglob('*'), key=lambda p: p.relative_to(directory).as_posix().casefold()):
        require(not path_is_reparse(path), 'Reparse entry in package')
        rel = safe_path(path.relative_to(directory).as_posix())
        if path.is_dir():
            continue
        require(path.is_file() and rel.casefold() not in seen, 'Invalid/duplicate package file')
        seen.add(rel.casefold())
        require(rel not in (PACKAGE, PACKAGE_SIG), 'Refuse replacing existing package metadata')
        size, checksum = digest_file(path)
        files.append({'path': rel, 'size': size, 'sha256': checksum})
    require('mangonotes.exe' in seen and 'portable.mode' in seen and files, 'Incomplete portable package')
    return canonical_json({'schemaVersion': 1, 'repo': REPO, 'tag': tag, 'keyId': key_id,
                           'databaseSchema': schema, 'files': files})


def build_setup_inventory(directory, tag, schema, key_id):
    require(directory.is_dir() and not path_is_reparse(directory), 'Unsafe setup package root')
    excluded = {'portable.mode', PACKAGE, PACKAGE_SIG, SETUP_INVENTORY}
    files, seen = {}, set()
    for path in sorted(directory.rglob('*'), key=lambda p:p.relative_to(directory).as_posix().casefold()):
        require(not path_is_reparse(path), 'Reparse entry in setup package')
        rel = safe_path(path.relative_to(directory).as_posix())
        if path.is_dir():
            continue
        if rel in excluded:
            require(rel != SETUP_INVENTORY, 'Refuse replacing existing setup inventory')
            continue
        require(path.is_file() and rel.casefold() not in seen, 'Invalid/duplicate setup package file')
        seen.add(rel.casefold())
        size, checksum = digest_file(path)
        files[rel] = {'size':size,'sha256':checksum}
    require(all(name in files for name in SETUP_REQUIRED), 'Incomplete setup payload')
    records = [{'path':name, **files[name]} for name in SETUP_ROOT_FILES]
    records.extend({'path':f'versions/{tag}/{name}', **value} for name,value in files.items())
    raw = canonical_json({'schemaVersion':1,'repo':REPO,'tag':tag,'keyId':key_id,
                          'databaseSchema':schema,'platform':'windows-setup','files':records})
    verify_setup_inventory(raw,tag,schema,key_id)
    return raw


def verify_setup_inventory(raw,tag,schema,key_id):
    require(0 < len(raw) <= 1024*1024, 'Setup inventory size')
    data = strict_json(raw)
    require(isinstance(data,dict) and set(data)=={'schemaVersion','repo','tag','keyId','databaseSchema','platform','files'}, 'Wrong setup inventory fields')
    require(data['schemaVersion']==1 and data['repo']==REPO and data['tag']==tag and data['keyId']==key_id and
            data['databaseSchema']==schema and data['platform']=='windows-setup','Setup inventory identity mismatch')
    require(isinstance(data['files'],list) and 1 <= len(data['files']) <= 20000, 'Invalid setup inventory count')
    entries, seen = {}, set()
    prefix = f'versions/{tag}/'
    for item in data['files']:
        require(isinstance(item,dict) and set(item)=={'path','size','sha256'}, 'Wrong setup record')
        path = safe_path(item['path'])
        require(path.casefold() not in seen and type(item['size']) is int and item['size']>=0 and
                isinstance(item['sha256'],str) and re.fullmatch('[a-f0-9]{64}',item['sha256']), 'Invalid setup record')
        seen.add(path.casefold())
        require(path in SETUP_ROOT_FILES or path.startswith(prefix), 'Uncontrolled setup root path')
        if path.startswith(prefix):
            rel = path[len(prefix):]
            require(rel and rel not in ('portable.mode',PACKAGE,PACKAGE_SIG,SETUP_INVENTORY), 'Invalid setup payload metadata')
            require(not re.fullmatch(r'(?i)unins[0-9]+\.(exe|dat|msg)',rel), 'Uninstaller state must not be managed inventory')
        entries[path] = (item['size'],item['sha256'])
    for name in SETUP_REQUIRED:
        require(prefix+name in entries, 'Missing setup required file')
    for name in SETUP_ROOT_FILES:
        require(name in entries and entries[name]==entries[prefix+name], 'Stable root launcher/sidecar inconsistent')
    for path in seen:
        parents=path.split('/')[:-1]
        require(not any('/'.join(parents[:i+1]) in seen for i in range(len(parents))), 'File and directory path collide')
    require(sum(size for size,_ in entries.values()) <= 2*1024**3, 'Oversize setup inventory')
    return data


def verify_inventory_archive(path, tag, schema, key_id, signed):
    with zipfile.ZipFile(path, 'r') as z:
        seen = set()
        directory_paths = set()
        entries = {}
        infos = z.infolist()
        require(len(infos) <= 40000 and sum(i.file_size for i in infos) <= 2 * 1024**3,
                'Portable archive exceeds bounded inventory')
        for info in infos:
            # zipfile Windows normalizes backslashes in ZipInfo.filename; Linux
            # does not. Reject the raw alias on every host before path checks.
            require(info.orig_filename == info.filename and '\\' not in info.orig_filename,
                    'Noncanonical raw ZIP entry path')
            require(info.filename.startswith(PREFIX), 'Unexpected portable ZIP root')
            rel = info.filename[len(PREFIX):]
            if info.is_dir():
                if rel:
                    safe_path(rel.rstrip('/'))
                    key = rel.rstrip('/').casefold()
                    require(key not in seen and key not in directory_paths, 'Duplicate or conflicting directory')
                    directory_paths.add(key)
                continue
            safe_path(rel)
            require(not stat.S_ISLNK(info.external_attr >> 16), 'ZIP symlink')
            require(rel.casefold() not in seen and rel.casefold() not in directory_paths, 'Duplicate or conflicting ZIP path')
            seen.add(rel.casefold())
            entries[rel] = info
        for path in seen | directory_paths:
            parents = path.split('/')[:-1]
            require(not any('/'.join(parents[:i+1]) in seen for i in range(len(parents))), 'File and directory path collide')
        require(PACKAGE in entries, 'Missing package inventory')
        require((PACKAGE_SIG in entries) == signed, 'Unexpected package signature status')
        require(entries[PACKAGE].file_size <= 1024 * 1024, 'Package inventory too large')
        raw = z.read(entries.pop(PACKAGE))
        sig = z.read(entries.pop(PACKAGE_SIG)) if signed else None
        data = strict_json(raw)
        require(set(data) == {'schemaVersion','repo','tag','keyId','databaseSchema','files'}, 'Wrong package fields')
        require(data['schemaVersion'] == 1 and data['repo'] == REPO and data['tag'] == tag and
                data['databaseSchema'] == schema and data['keyId'] == key_id, 'Inventory identity mismatch')
        require(isinstance(data['files'], list) and 1 <= len(data['files']) <= 20000, 'Invalid inventory count')
        require('MANGOnotes.exe' in entries and 'portable.mode' in entries, 'Missing portable identity')
        for record in data['files']:
            require(set(record) == {'path','size','sha256'}, 'Wrong inventory record')
            rel = safe_path(record['path'])
            require(rel in entries and type(record['size']) is int and record['size'] >= 0 and
                    re.fullmatch('[a-f0-9]{64}', record['sha256']), 'Invalid inventory file record')
            info = entries.pop(rel)
            require(info.file_size == record['size'], 'Package file size mismatch')
            with z.open(info) as stream:
                require(digest_stream(stream) == (record['size'], record['sha256']), 'Package file hash mismatch')
        require(not entries, 'Unmanaged file in release package')
        return raw, sig


PSS = ['-sigopt', 'rsa_padding_mode:pss', '-sigopt', 'rsa_pss_saltlen:32', '-sigopt', 'rsa_mgf1_md:sha256']


def sign_bytes(data, key, anchor):
    # The private key is a temporary 0600 file, outside repository and artifacts.
    raw = openssl(['dgst', '-sha256', '-sign', key, *PSS], data)
    require(len(raw) == 384, 'Unexpected RSA signature size')
    verify_bytes(data, base64.b64encode(raw) + b'\n', anchor)
    return base64.b64encode(raw) + b'\n'


def verify_bytes(data, signature, anchor):
    require(len(signature) <= 520, 'Oversize signature')
    raw = base64.b64decode(signature.strip(), validate=True)
    require(len(raw) == 384 and base64.b64encode(raw) == signature.strip(), 'Invalid signature encoding')
    with tempfile.TemporaryDirectory(prefix='mango-public-signature-') as tmp:
        p = Path(tmp) / 'sig.bin'
        p.write_bytes(raw)
        openssl(['dgst', '-sha256', '-verify', anchor, '-signature', p, *PSS], data)


def sign_release(anchor, apk, setup, portable, setup_inventory, output, commit, version=None):
    tag, code, schema = version or source_version()
    der, key_id = public_anchor(anchor)
    require(re.fullmatch('[a-f0-9]{40}', commit), 'Invalid release commit')
    secret = os.environ.pop('MANGO_UPDATE_SIGNING_KEY', '')
    require(secret.startswith('-----BEGIN PRIVATE KEY-----') and '-----END PRIVATE KEY-----' in secret, 'Missing production signing key')
    require(not any((output / name).exists() for name in (MANIFEST,SIGNATURE,SETUP_INVENTORY_ASSET)), 'Release metadata already exists')
    require(apk.name == ASSETS['android-arm64'] and setup.name == ASSETS['windows-setup'] and portable.name == ASSETS['windows-portable'], 'Wrong release artifact name')
    require(setup_inventory.name == SETUP_INVENTORY_ASSET and setup_inventory.stat().st_size <= 1024*1024, 'Unexpected setup inventory file')
    setup_inventory_bytes=setup_inventory.read_bytes()
    verify_setup_inventory(setup_inventory_bytes,tag,schema,key_id)
    package_bytes, _ = verify_inventory_archive(portable, tag, schema, key_id, False)
    with tempfile.TemporaryDirectory(prefix='mango-release-signing-') as tmp:
        key = Path(tmp) / 'private.pem'
        fd = os.open(key, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, 'wb') as f:
            f.write(secret.encode('ascii'))
        del secret
        require(openssl(['pkey','-in',key,'-pubout','-outform','DER']) == der, 'Release key does not match pinned publisher anchor')
        package_signature = sign_bytes(package_bytes, key, anchor)
        # Only add the detached signature; preserve bytes and compressed entries
        # that were actually built and tested on Windows. Reverify every file.
        with zipfile.ZipFile(portable, 'a', compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr(PREFIX + PACKAGE_SIG, package_signature)
        package_after, embedded = verify_inventory_archive(portable, tag, schema, key_id, True)
        require(package_after == package_bytes and embedded == package_signature, 'Package changed during signature injection')
        verify_bytes(package_after, embedded, anchor)
        assets = []
        for platform, path in [('windows-setup', setup), ('windows-portable', portable), ('android-arm64', apk)]:
            size, checksum = digest_file(path)
            require(size > 0, 'Empty release artifact')
            data = {'name': path.name, 'platform': platform, 'size': size, 'sha256': checksum}
            if platform == 'windows-portable':
                data['packageManifestSha256'] = sha(package_bytes)
            elif platform == 'windows-setup':
                data['packageManifestSha256'] = sha(setup_inventory_bytes)
            assets.append(data)
        metadata = canonical_json({'schemaVersion': 1,'repo': REPO,'tag': tag,'commitSha': commit,
                                   'keyId': key_id,'minUpdaterVersion': MIN_UPDATER,
                                   'androidVersionCode': code,'databaseSchema': schema,'assets': assets})
        detached = sign_bytes(metadata, key, anchor)
        (output / MANIFEST).write_bytes(metadata)
        (output / SIGNATURE).write_bytes(detached)
        (output / SETUP_INVENTORY_ASSET).write_bytes(setup_inventory_bytes)
    print(f'Verified publisher signatures: {key_id}, {tag}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--anchor', type=Path, default=ROOT / 'assets/update/publisher-public.pem')
    subs = parser.add_subparsers(dest='command', required=True)
    package = subs.add_parser('inventory')
    package.add_argument('--directory', type=Path, required=True)
    setup_package=subs.add_parser('setup-inventory')
    setup_package.add_argument('--directory',type=Path,required=True)
    setup_package.add_argument('--asset',type=Path,required=True)
    release = subs.add_parser('release')
    for name in ('apk', 'setup', 'portable', 'setup-inventory', 'output'):
        release.add_argument('--' + name, type=Path, required=True)
    release.add_argument('--commit', required=True)
    args = parser.parse_args()
    if args.command == 'inventory':
        tag, _, schema = source_version()
        _, key_id = public_anchor(args.anchor)
        raw = build_inventory(args.directory, tag, schema, key_id)
        (args.directory / PACKAGE).write_bytes(raw)
    elif args.command=='setup-inventory':
        require(args.asset.name==SETUP_INVENTORY_ASSET and not args.asset.exists(),'Unexpected setup inventory output')
        tag,_,schema=source_version();_,key_id=public_anchor(args.anchor)
        data=build_setup_inventory(args.directory,tag,schema,key_id)
        (args.directory/SETUP_INVENTORY).write_bytes(data)
        args.asset.write_bytes(data)
    else:
        sign_release(args.anchor,args.apk,args.setup,args.portable,args.setup_inventory,args.output,args.commit)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, TypeError, KeyError, zipfile.BadZipFile) as error:
        raise SystemExit(f'Update metadata validation failed: {error}') from None
