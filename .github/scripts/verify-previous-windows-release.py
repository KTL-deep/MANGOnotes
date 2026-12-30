"""Verify already-published Windows assets with the pinned public key (CI only)."""
from pathlib import Path
import importlib.util
import re
import sys

spec = importlib.util.spec_from_file_location('release_signing', Path(__file__).with_name('sign-update-release.py'))
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)


def verify(directory: Path, tag: str) -> None:
    S.require(re.fullmatch(r'v(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})', tag), 'Invalid previous tag')
    anchor = Path(__file__).resolve().parents[2] / 'assets/update/publisher-public.pem'
    _, key_id = S.public_anchor(anchor)
    manifest_file = directory / S.MANIFEST
    S.require(manifest_file.stat().st_size <= 64 * 1024, 'Oversize previous signed manifest')
    payload = manifest_file.read_bytes()
    S.verify_bytes(payload, (directory / S.SIGNATURE).read_bytes(), anchor)
    manifest = S.strict_json(payload)
    S.require(manifest['schemaVersion'] == 1 and manifest['repo'] == S.REPO and manifest['tag'] == tag and manifest['keyId'] == key_id, 'Previous release identity mismatch')
    schema = manifest['databaseSchema']
    S.require(type(schema) is int and schema > 0, 'Invalid previous schema')
    for platform in ('windows-setup', 'windows-portable'):
        matched = [a for a in manifest['assets'] if a['platform'] == platform]
        S.require(len(matched) == 1, 'Missing or duplicate signed Windows asset')
        asset = matched[0]
        name = S.ASSETS[platform]
        S.require(asset['name'] == name and S.digest_file(directory / name) == (asset['size'], asset['sha256']), 'Previous Windows asset digest mismatch')
        if platform == 'windows-setup':
            inventory = (directory / S.SETUP_INVENTORY_ASSET).read_bytes()
            S.verify_setup_inventory(inventory, tag, schema, key_id)
        else:
            inventory, signature = S.verify_inventory_archive(directory / name, tag, schema, key_id, True)
            S.verify_bytes(inventory, signature, anchor)
        S.require(S.sha(inventory) == asset['packageManifestSha256'], 'Previous signed inventory digest mismatch')
    print(f'Pinned publisher signature and both Windows assets verified for {tag}')


if __name__ == '__main__':
    verify(Path(sys.argv[1]), sys.argv[2])