#!/usr/bin/env python3
"""Install the exact published production ARM64 APKs, then the signed candidate.

This is a non-destructive UI smoke on a disposable CI emulator. It never uses
run-as, production credentials, a signing key, or real cloud data. A separate
QA job exercises detailed database/Keystore fixtures on debug equivalents.
"""
from __future__ import annotations
import argparse, importlib.util, os, re, subprocess, time, xml.etree.ElementTree as ET
from pathlib import Path

APP = 'studio.folio.app'
ACTIVITY = APP + '/.MainActivity'

def adb(*args, required=True):
    p=subprocess.run(['adb',*map(str,args)],capture_output=True,timeout=180)
    if required and p.returncode:
        raise RuntimeError(f'adb {args[0]} failed: '+p.stderr.decode(errors='replace')[-1000:])
    return p.stdout.decode(errors='replace')

def app_present(): return 'package:' in adb('shell','pm','path',APP,required=False)

def verify_signer(candidate, previous, expected_previous_version):
    p=Path(__file__).with_name('verify-release-apk.py')
    spec=importlib.util.spec_from_file_location('release_apk',p)
    verifier=importlib.util.module_from_spec(spec);spec.loader.exec_module(verifier)
    sdk=os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME']
    tools=Path(sdk)/'build-tools'/'35.0.0'
    pubspec=Path(__file__).resolve().parents[2]/'pubspec.yaml'
    match=re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$',pubspec.read_text(encoding='utf-8'),re.M)
    if not match: raise ValueError('Missing candidate version/build number')
    expected_version,expected_code=match.groups()
    old_code,old_version=verifier.inspect(previous,tools,production=True)
    if old_version!=expected_previous_version:
        raise ValueError('Actual published baseline version mismatch')
    if expected_previous_version=='1.11.0' and old_code!=47:
        raise ValueError('Historical edition build code mismatch')
    if verifier.inspect(candidate,tools,production=True)!=(int(expected_code),expected_version) or old_code>=int(expected_code):
        raise ValueError('Candidate identity or upgrade version mismatch')
    return expected_version

def ui():
    file='/data/local/tmp/mango-production-smoke.xml'
    adb('shell','uiautomator','dump',file)
    return list(ET.fromstring(adb('shell','cat',file)).iter('node'))

def wait_nodes(match,description):
    for _ in range(25):
        try:
            nodes=ui(); result=match(nodes)
            if isinstance(result, ET.Element) or result:return result
        except (RuntimeError,ET.ParseError): pass
        time.sleep(1)
    raise RuntimeError('UI did not show '+description)

def desc_contains(node,value): return value in node.get('content-desc','')

def tap(node):
    parts=re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',node.get('bounds',''))
    if not parts:raise ValueError('Invalid UI node bounds')
    x1,y1,x2,y2=map(int,parts.groups())
    if x2<=x1 or y2<=y1:raise ValueError('Unclickable UI element')
    adb('shell','input','tap',(x1+x2)//2,(y1+y2)//2);time.sleep(.6)

def find_desc(value):
    return wait_nodes(lambda nodes:next((n for n in nodes if desc_contains(n,value)),None),value)

def launch():
    result=adb('shell','am','start','-W','-n',ACTIVITY)
    if 'Status: ok' not in result:raise RuntimeError('Production APK did not launch')
    # The folder screen can use a count suffix after All Notes.
    tap(find_desc('All Notes'))
    find_desc('New note')

def fields():
    return wait_nodes(lambda ns: [n for n in ns if n.get('class')=='android.widget.EditText'] if sum(n.get('class')=='android.widget.EditText' for n in ns)>=2 else None,'editable note fields')

def enter(node,value):
    tap(node)
    # Native ARM translation on a CI x86 emulator may drop a burst of
    # injected KeyEvents even though ordinary user IME input is functional.
    # Inject one ASCII character at a time; this checks persistence, not speed.
    if not re.fullmatch(r'[A-Za-z0-9]+',value):raise ValueError('Non-ASCII fixture')
    for char in value:
        adb('shell','input','text',char);time.sleep(.15)
    time.sleep(.8)

def add_note(title,body):
    tap(find_desc('New note'))
    enter(fields()[0],title)
    enter(fields()[1],body)
    wait_nodes(lambda ns:any(n.get('text')==body for n in ns),'synthetic note body')
    # Hide the keyboard and return to the notes list using the app's button.
    adb('shell','input','keyevent','4');time.sleep(.6)
    tap(wait_nodes(lambda ns:next((n for n in ns if n.get('content-desc')=='Notes'),None),'Notes back button'))
    find_desc(title)

def verify_note(title,body):
    tap(find_desc(title))
    wait_nodes(lambda ns: any(n.get('text')==title for n in ns) and any(n.get('text')==body for n in ns),'retained synthetic title and body')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('previous_latest',type=Path);p.add_argument('previous_standard',type=Path);p.add_argument('previous_voice',type=Path);p.add_argument('candidate',type=Path)
    a=p.parse_args()
    if os.getenv('GITHUB_ACTIONS')!='true' or not re.fullmatch(r'emulator-\d+',adb('get-serialno').strip()) or adb('shell','getprop','ro.kernel.qemu').strip()!='1':
        raise ValueError('A disposable GitHub CI emulator is required')
    if 'arm64-v8a' not in adb('shell','getprop','ro.product.cpu.abilist').strip().split(','):
        raise ValueError('CI emulator must support the actual ARM64 APK (native or translation)')
    if app_present(): raise ValueError('Refusing to alter an existing Mango installation')
    # No account initialization or remote sync. APKs are already local.
    adb('shell','svc','wifi','disable'); adb('shell','svc','data','disable')
    previous_version=os.environ['MANGO_PREVIOUS_VERSION']
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+',previous_version):raise ValueError('Invalid latest baseline version')
    for edition,previous,version in [('Latest',a.previous_latest,previous_version),('Standard',a.previous_standard,'1.11.0'),('Voice',a.previous_voice,'1.11.0')]:
        if app_present():raise ValueError('Scenario must start with an empty emulator profile')
        candidate_version=verify_signer(a.candidate,previous,version)
        title='Qa'+edition;body='Body'+edition
        adb('install',previous);launch();add_note(title,body)
        adb('shell','am','force-stop',APP)
        # Install without uninstalling, data clearing or downgrade flag.
        adb('install','-r',a.candidate);launch();verify_note(title,body)
        adb('shell','am','force-stop',APP);adb('uninstall',APP)
        print(f'Published {edition} v{version} -> signed unified Mango {candidate_version}: in-place ARM64 upgrade and UI note retention passed.')
if __name__=='__main__':main()
