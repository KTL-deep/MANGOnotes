#!/usr/bin/env python3
"""Create the portable ZIP with literal POSIX names on every host OS.

Windows PowerShell 5 Compress-Archive emits raw backslashes; Python on Windows
normalizes those on read, hiding a broken archive from local checks. Do not rely
on platform path conversion. Validate the final unsigned inventory byte-for-byte.
"""
import argparse
import importlib.util
import os
from pathlib import Path
import shutil
import stat
import tempfile
import zipfile

spec = importlib.util.spec_from_file_location('release_signer', Path(__file__).with_name('sign-update-release.py'))
signer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signer)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checked_stat(path, directory=False):
    st = path.lstat()
    require(not path.is_symlink() and not getattr(st, 'st_file_attributes', 0) & 0x400,
            'Reparse or symbolic link in package')
    require(stat.S_ISDIR(st.st_mode) if directory else stat.S_ISREG(st.st_mode) and st.st_nlink == 1,
            'Unsafe package file or hardlink')
    return st


def safe_relative(rel):
    signer.safe_path(rel)
    require(len(rel) <= 512 and all(len(part) <= 200 for part in rel.split('/')),
            'Package path exceeds native updater limits')
    require(not rel.split('/')[0].casefold().startswith(('.mango-update', 'folio.sqlite')),
            'Protected updater or user path')
    require(rel.casefold() not in (signer.PACKAGE_SIG.casefold(), signer.SETUP_INVENTORY.casefold()),
            'Unexpected signed or Setup inventory in unsigned Portable package')
    return rel


def entries(directory):
    checked_stat(directory, True)
    seen = set()
    def walk(path, prefix=''):
        checked_stat(path, True)
        with os.scandir(path) as iterator:
            children = sorted(iterator, key=lambda e: (e.name.casefold(), e.name))
        for entry in children:
            rel = safe_relative(prefix + entry.name)
            key = rel.casefold()
            require(key not in seen, 'Case-insensitive package path collision')
            seen.add(key)
            require(len(seen) <= 40000, 'Too many package entries')
            item = Path(entry.path)
            st = item.lstat()
            if stat.S_ISDIR(st.st_mode):
                checked_stat(item, True)
                yield item, rel + '/', True
                yield from walk(item, rel + '/')
            else:
                checked_stat(item)
                yield item, rel, False
    yield from walk(directory)


def zip_info(name, directory=False):
    # Explicit names + metadata: no Windows path conversion, local timestamps,
    # NTFS flags, executable mode surprises or creator-system ambiguity.
    info = zipfile.ZipInfo(signer.PREFIX + name, (1980, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = ((stat.S_IFDIR | 0o755) << 16 | 0x10) if directory else ((stat.S_IFREG | 0o644) << 16)
    info.compress_type = zipfile.ZIP_STORED if directory else zipfile.ZIP_DEFLATED
    return info


def create_archive(directory, destination, require_inventory=False):
    directory = Path(directory).absolute()
    destination = Path(destination).absolute()
    require(directory.name == signer.PREFIX.rstrip('/'), 'Unexpected portable package root')
    require(not destination.is_relative_to(directory), 'ZIP output inside package')
    require(destination.suffix.lower() == '.zip', 'ZIP output must have .zip extension')
    for path in (directory, *directory.parents, destination.parent, *destination.parent.parents):
        checked_stat(path, True)
    if destination.exists() or destination.is_symlink():
        checked_stat(destination)
    inventory = directory / signer.PACKAGE
    has_inventory = inventory.exists() or inventory.is_symlink()
    require(has_inventory or not require_inventory, 'Missing package inventory')
    if has_inventory:
        checked_stat(inventory)
        require(inventory.stat().st_size <= 1024 * 1024, 'Package inventory too large')
        raw = inventory.read_bytes()
        metadata = signer.strict_json(raw)
    source_entries = list(entries(directory))
    total = sum(checked_stat(path).st_size for path, _, is_dir in source_entries if not is_dir)
    require(total <= 2 * 1024**3, 'Package exceeds native updater size limit')
    fd, temp_name = tempfile.mkstemp(prefix='.mango-portable-', suffix='.zip', dir=destination.parent)
    os.close(fd)
    temp = Path(temp_name)
    try:
        with zipfile.ZipFile(temp, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as archive:
            archive.writestr(zip_info('', True), b'')
            for path, rel, is_dir in source_entries:
                if is_dir:
                    checked_stat(path, True)
                    archive.writestr(zip_info(rel, True), b'')
                    continue
                before = checked_stat(path)
                info = zip_info(rel)
                info.file_size = before.st_size
                with path.open('rb') as source, archive.open(info, 'w') as dest:
                    opened = os.fstat(source.fileno())
                    require(stat.S_ISREG(opened.st_mode) and opened.st_nlink == 1 and
                            (opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns) ==
                            (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns),
                            'Package input changed before read')
                    shutil.copyfileobj(source, dest, length=1024 * 1024)
                    after = os.fstat(source.fileno())
                    require((after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns) ==
                            (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns),
                            'Package input changed during read')
                final = checked_stat(path)
                require((final.st_dev, final.st_ino, final.st_size, final.st_mtime_ns) ==
                        (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns),
                        'Package input replaced during read')
        # Independent check of unnormalized names, plus exactly the production
        # signer's inventory validation when this is a release package.
        with zipfile.ZipFile(temp, 'r') as archive:
            require(all(info.orig_filename == info.filename and '\\' not in info.orig_filename and
                        info.filename.startswith(signer.PREFIX) for info in archive.infolist()),
                    'Portable ZIP contains noncanonical raw entry name')
        if has_inventory:
            verified, _ = signer.verify_inventory_archive(temp, metadata['tag'], metadata['databaseSchema'],
                                                            metadata['keyId'], False)
            require(verified == raw, 'Portable inventory bytes changed')
        if destination.exists() or destination.is_symlink():
            checked_stat(destination)
        os.replace(temp, destination)
    finally:
        if temp.exists():
            temp.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--require-inventory', action='store_true')
    args = parser.parse_args()
    create_archive(args.directory, args.output, args.require_inventory)


if __name__ == '__main__':
    main()
