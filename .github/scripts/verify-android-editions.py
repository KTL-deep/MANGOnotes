#!/usr/bin/env python3
"""Verify the unified GMS-free Mango Android APK and byte-identical legacy alias."""
from __future__ import annotations
import argparse, hashlib, os, re, struct, subprocess, zipfile
from pathlib import Path

def dex_classes(data: bytes):
    if not data.startswith(b'dex\n') or len(data)<112:
        raise ValueError('invalid dex')
    def u32(offset): return struct.unpack_from('<I',data,offset)[0]
    strings,string_off,types,type_off=u32(56),u32(60),u32(64),u32(68)
    classes,class_off=u32(96),u32(100)
    if string_off+4*strings>len(data) or type_off+4*types>len(data) or class_off+32*classes>len(data):
        raise ValueError('invalid dex table')
    for n in range(classes):
        t=u32(class_off+32*n)
        if t>=types: raise ValueError('invalid type id')
        s=u32(type_off+4*t)
        if s>=strings: raise ValueError('invalid string id')
        offset=u32(string_off+4*s)
        # UTF-16 length in ULEB128, then zero-terminated MUTF8.
        for _ in range(5):
            if offset>=len(data): raise ValueError('invalid descriptor')
            b=data[offset];offset+=1
            if b<128:break
        else: raise ValueError('invalid descriptor length')
        end=data.find(b'\0',offset)
        if end<0: raise ValueError('unterminated descriptor')
        yield data[offset:end].decode('utf-8','replace')

NOTICES = {
    'Mango-MIT.txt': 'LICENSE',
    'TinyASR-GPLv3.txt': 'native/tinyasr/LICENSE',
    'Silero-MIT.txt': 'native/tinyasr/SILERO-LICENSE.txt',
    'Rust-LICENSE-MIT': 'native/tinyasr/notices/Rust-LICENSE-MIT',
    'Rust-LICENSE-APACHE': 'native/tinyasr/notices/Rust-LICENSE-APACHE',
    'Rust-COPYRIGHT': 'native/tinyasr/notices/Rust-COPYRIGHT',
    'TinyASR-Origin.md': 'native/tinyasr/ORIGIN.md',
    'Corresponding-Source.md': 'docs/tinyasr.md',
}
ROOT = Path(__file__).resolve().parents[2]

def executable(tool: Path, name: str) -> Path:
    suffix = '.bat' if name == 'apksigner' else '.exe'
    result = tool / (name + suffix if os.name == 'nt' else name)
    if not result.is_file(): raise ValueError(f'Android SDK tool missing: {name}')
    return result

def inspect(apk, abi, tool, release):
    with zipfile.ZipFile(apk) as z:
        names=z.namelist()
        if len(set(names)) != len(names): raise ValueError('duplicate APK members')
        dex=[n for n in names if re.fullmatch(r'classes(?:\d+)?\.dex',n)]
        if not dex:raise ValueError('missing dex')
        google=sum(c.startswith('Lcom/google/android/gms/') for n in dex for c in dex_classes(z.read(n)))
        asr=[n for n in names if re.search(r'(^|/)libtinyasr\.so$',n)]
        if google or asr!=[f'lib/{abi}/libtinyasr.so']:
            raise ValueError('Mango APK contains GMS classes or incorrect ASR library')
        prefix='assets/mango-voice-notices/'
        packaged={n[len(prefix):] for n in names if n.startswith(prefix) and not n.endswith('/')}
        if packaged!=set(NOTICES): raise ValueError('Mango missing TinyASR licensing/provenance assets')
        for name, source in NOTICES.items():
            if z.read(prefix+name)!=(ROOT/source).read_bytes():
                raise ValueError('Mango notice failed exact byte verification: '+name)
        library=z.read(asr[0])
        machine={'arm64-v8a':183,'x86_64':62}[abi]
        if len(library)<64 or library[:6]!=b'\x7fELF\x02\x01' or struct.unpack_from('<H',library,18)[0]!=machine:
            raise ValueError('TinyASR ELF architecture does not match packaged ABI')
        if release:
            app=z.read(f'lib/{abi}/libapp.so')
            if b'tinyasr_load_file' not in app:
                raise ValueError('Dart AOT TinyASR entry point is absent')
    manifest=subprocess.check_output([str(executable(tool,'aapt')),'dump','xmltree',str(apk),'AndroidManifest.xml'],text=True,encoding='utf-8',errors='replace')
    if re.search(r'com\.google\.android\.gms|GoogleApiActivity',manifest):
        raise ValueError('Mango manifest references GMS')
    badging=subprocess.check_output([str(executable(tool,'aapt')),'dump','badging',str(apk)],text=True,encoding='utf-8',errors='replace')
    if "application-label:'Mango'" not in badging: raise ValueError('wrong application label')
    package=re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'",badging,re.M)
    if not package or package.groups()!=('studio.folio.app','48','1.12.0'):raise ValueError('wrong package/version')
    native=re.search(r"^native-code:\s*(.*?)\s*$",badging,re.M)
    if not native or re.findall(r"'([^']+)'",native.group(1))!=[abi]:raise ValueError('wrong native ABI')
    certs=subprocess.check_output([str(executable(tool,'apksigner')),'verify','--print-certs',str(apk)],text=True,encoding='utf-8',errors='replace')
    pins=re.findall(r'Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})',certs,re.I)
    if len(pins)!=1:raise ValueError('unexpected signer count')
    print(f'Mango {abi}: {google} GMS-defined classes, {len(asr)} TinyASR libraries; manifest/AOT checked')
    return package.groups(),pins[0]

def sha256(path):
    with path.open('rb') as handle: return hashlib.file_digest(handle,'sha256').hexdigest()

def main():
    p=argparse.ArgumentParser()
    p.add_argument('mango',type=Path);p.add_argument('legacy_alias',type=Path)
    p.add_argument('--abi',choices=['arm64-v8a','x86_64'],required=True)
    p.add_argument('--release',action='store_true')
    p.add_argument('--production',action='store_true')
    a=p.parse_args()
    sdk=os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME']
    tools=Path(sdk)/'build-tools'/'35.0.0'
    if a.mango.stat().st_size != a.legacy_alias.stat().st_size or sha256(a.mango)!=sha256(a.legacy_alias):
        raise ValueError('Legacy Android APK alias must be byte-identical to Mango')
    _,pin=inspect(a.mango,a.abi,tools,a.release)
    if a.production and pin.lower()!='219c8cfe19159051feabd8f5c3cbadd47f2a9d2adf05b249c74e2071a5e2c859':
        raise ValueError('Production signer does not match previous stable pin')
    print(f'Identical Android alias: SHA-256 {sha256(a.mango)}')
if __name__=='__main__':main()
