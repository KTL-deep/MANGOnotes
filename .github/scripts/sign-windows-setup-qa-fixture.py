#!/usr/bin/env python3
"""Sign disposable Windows Setup QA fixtures ONLY. Never reads the release secret."""
import argparse
import importlib.util
import os
from pathlib import Path

SPEC=importlib.util.spec_from_file_location('sign_update',Path(__file__).with_name('sign-update-release.py'))
S=importlib.util.module_from_spec(SPEC);SPEC.loader.exec_module(S)


def main():
    p=argparse.ArgumentParser()
    for key in ('private','public','production-anchor','setup','setup-inventory','portable','portable-inventory','output'):
        p.add_argument('--'+key,type=Path,required=True)
    p.add_argument('--tag',required=True);p.add_argument('--version-code',type=int,required=True)
    p.add_argument('--commit',required=True)
    a=p.parse_args()
    S.require(os.environ.get('GITHUB_ACTIONS')=='true' and os.environ.get('MANGO_SYNTHETIC_SETUP_QA')=='1', 'Disposable CI fixture signer only')
    # The test signer can never use the production key, even if a caller
    # accidentally passes its public anchor. No release secret is consumed.
    S.require(not os.environ.get('MANGO_UPDATE_SIGNING_KEY'),'Production secret must not exist in QA')
    der,kid=S.public_anchor(a.public);real,_=S.public_anchor(a.production_anchor)
    S.require(der!=real,'Synthetic key must differ from production')
    S.require(S.openssl(['pkey','-in',a.private,'-pubout','-outform','DER'])==der,'Wrong synthetic signer')
    S.require(a.tag in ('v1.12.7','v1.12.8') and a.version_code in (55,56),'Unexpected fixture version')
    S.require(a.tag==f'v1.12.{a.version_code-48}','Fixture version mismatch')
    setup_inventory=a.setup_inventory.read_bytes();S.verify_setup_inventory(setup_inventory,a.tag,2,kid)
    portable_inv=a.portable_inventory.read_bytes();checked,_=S.verify_inventory_archive(a.portable,a.tag,2,kid,False)
    S.require(checked==portable_inv,'Fixture Portable inventory differs')
    setup_size,setup_hash=S.digest_file(a.setup);port_size,port_hash=S.digest_file(a.portable)
    S.require(a.setup.name==S.ASSETS['windows-setup'] and a.portable.name==S.ASSETS['windows-portable'],'Wrong fixture names')
    placeholder=b'Synthetic Android metadata only; no APK in Setup QA.'
    metadata=S.canonical_json({'schemaVersion':1,'repo':S.REPO,'tag':a.tag,'commitSha':a.commit,'keyId':kid,'minUpdaterVersion':'1.12.7','androidVersionCode':a.version_code,'databaseSchema':2,'assets':[
        {'name':S.ASSETS['windows-setup'],'platform':'windows-setup','size':setup_size,'sha256':setup_hash,'packageManifestSha256':S.sha(setup_inventory)},
        {'name':S.ASSETS['windows-portable'],'platform':'windows-portable','size':port_size,'sha256':port_hash,'packageManifestSha256':S.sha(portable_inv)},
        {'name':S.ASSETS['android-arm64'],'platform':'android-arm64','size':len(placeholder),'sha256':S.sha(placeholder)},
    ]})
    signature=S.sign_bytes(metadata,a.private,a.public)
    S.require(not (a.output/S.MANIFEST).exists() and not (a.output/S.SIGNATURE).exists(),'Existing fixture metadata')
    (a.output/S.MANIFEST).write_bytes(metadata);(a.output/S.SIGNATURE).write_bytes(signature)
    print(f'Synthetic Setup manifest verified for {a.tag}, {kid}')

if __name__=='__main__':main()
