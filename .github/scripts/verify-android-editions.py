#!/usr/bin/env python3
"""Verify binary separation for the two Android editions, no private keys read."""
from __future__ import annotations
import argparse, os, re, struct, subprocess, zipfile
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

def inspect(apk, edition, abi, tool, release):
    with zipfile.ZipFile(apk) as z:
        names=z.namelist()
        dex=[n for n in names if re.fullmatch(r'classes(?:\d+)?\.dex',n)]
        if not dex:raise ValueError('missing dex')
        google=sum(c.startswith('Lcom/google/android/gms/') for n in dex for c in dex_classes(z.read(n)))
        asr=[n for n in names if re.search(r'(^|/)libtinyasr\.so$',n)]
        if edition=='speech':
            if google or asr!=[f'lib/{abi}/libtinyasr.so']:
                raise ValueError('Voice APK contains GMS classes or incorrect ASR library')
        else:
            if not google or asr:
                raise ValueError('Mango APK missing GMS or containing ASR native library')
        if release:
            app=z.read(f'lib/{abi}/libapp.so')
            api=b'tinyasr_load_file'
            if (api in app)!=(edition=='speech'):
                raise ValueError('Dart AOT TinyASR code separation failed')
    manifest=subprocess.check_output([str(tool/'aapt'),'dump','xmltree',str(apk),'AndroidManifest.xml'],text=True)
    if edition=='speech' and re.search(r'com\.google\.android\.gms|GoogleApiActivity',manifest):
        raise ValueError('Voice manifest references GMS')
    badging=subprocess.check_output([str(tool/'aapt'),'dump','badging',str(apk)],text=True)
    label='Mango Voice' if edition=='speech' else 'Mango'
    if f"application-label:'{label}'" not in badging:
        raise ValueError('wrong edition label')
    package=re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'",badging,re.M)
    if not package or package.group(1)!='studio.folio.app':raise ValueError('wrong package')
    if f"'{abi}'" not in re.search(r"^native-code:.*$",badging,re.M).group():
        raise ValueError('wrong native ABI')
    certs=subprocess.check_output([str(tool/'apksigner'),'verify','--print-certs',str(apk)],text=True)
    pins=re.findall(r'Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})',certs,re.I)
    if len(pins)!=1:raise ValueError('unexpected signer count')
    print(f'{label} {abi}: {google} GMS-defined classes, {len(asr)} TinyASR libraries; manifest/AOT checked')
    return package.groups(),pins[0]

def main():
    p=argparse.ArgumentParser()
    p.add_argument('standard',type=Path);p.add_argument('speech',type=Path)
    p.add_argument('--abi',choices=['arm64-v8a','x86_64'],required=True)
    p.add_argument('--release',action='store_true')
    a=p.parse_args()
    sdk=os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME']
    tools=Path(sdk)/'build-tools'/'35.0.0'
    if inspect(a.standard,'standard',a.abi,tools,a.release)!=inspect(a.speech,'speech',a.abi,tools,a.release):
        raise ValueError('editions have different package, version or signer')
    print('Same package, versionCode/versionName and signer for both editions.')
if __name__=='__main__':main()
