#!/usr/bin/env python3
"""Mount a DMG read-only on macOS and verify its structure and release metadata.

Real Finder visual review is a separate gate; use --capture with a GUI login.
"""
import argparse
import hashlib
import json
import os
import platform
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path


def command(args,timeout=120):
    return subprocess.run(args,capture_output=True,timeout=timeout,check=False)


def filehash(path):
    h=hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda:stream.read(1024*1024),b''):h.update(block)
    return h.hexdigest()


def verify(dmg,layout=None,capture=None,source_app=None):
    if platform.system()!='Darwin':
        raise RuntimeError('DMG mounting/verification requires macOS')
    if not dmg.is_file():raise FileNotFoundError(dmg)
    result={'dmg':str(dmg.resolve()),'sha256':filehash(dmg),
            'structure':'NOT_CHECKED','finder_visual':'NOT_CHECKED','notarization':'NOT_CHECKED'}
    check=command(['hdiutil','verify',str(dmg)],timeout=180)
    result['hdiutil_verify']='PASS' if check.returncode==0 else 'FAIL'
    if check.returncode:raise RuntimeError(f'hdiutil verify failed: {check.stderr.decode(errors="replace")[-700:]}')
    att=command(['hdiutil','attach','-readonly','-nobrowse','-plist',str(dmg)],timeout=180)
    if att.returncode:raise RuntimeError('Mount failed: '+att.stderr.decode(errors='replace')[-700:])
    root=None
    devices=[]
    try:
        info=plistlib.loads(att.stdout)
        devices=[v.get('dev-entry') for v in info.get('system-entities',[]) if v.get('dev-entry')]
        points=[v.get('mount-point') for v in info.get('system-entities',[]) if v.get('mount-point')]
        if len(points)!=1: raise RuntimeError(f'Expected one mounted volume, got {points}')
        root=Path(points[0])
        names=os.listdir(root)
        apps=[root/p for p in names if p.endswith('.app') and (root/p).is_dir()]
        if len(apps)!=1: raise RuntimeError(f'Expected exactly one .app, got: {[str(a) for a in apps]}')
        app=apps[0]
        link=root/'Applications'
        if not link.is_symlink() or os.readlink(link)!='/Applications':
            raise RuntimeError('Applications must be a real symlink targeting /Applications')
        extras=[name for name in names if not name.startswith('.') and name not in {app.name,'Applications'}]
        if extras: raise RuntimeError(f'Unexpected visible root items: {extras}')
        if not (root/'.DS_Store').is_file():raise RuntimeError('Missing Finder view metadata (.DS_Store)')
        plist=app/'Contents'/'Info.plist'
        if not plist.is_file(): raise RuntimeError('Application missing Info.plist')
        with plist.open('rb') as f: data=plistlib.load(f)
        sig=command(['codesign','--verify','--deep','--strict',str(app)],timeout=90)
        signing='VALID' if sig.returncode==0 else 'INVALID_OR_UNSIGNED'
        src_signing='NOT_PROVIDED'
        if source_app:
            if not (source_app/'Contents'/'Info.plist').is_file():
                raise RuntimeError('Invalid source_app for signature comparison')
            sc=command(['codesign','--verify','--deep','--strict',str(source_app)],timeout=90)
            src_signing='VALID' if sc.returncode==0 else 'INVALID_OR_UNSIGNED'
            if src_signing=='VALID' and signing!='VALID':
                raise RuntimeError('Source code signature was valid, packaged signature is not')
        result.update({'mounted_volume':root.name,'app':app.name,
                       'version':data.get('CFBundleShortVersionString'),
                       'min_macos':data.get('LSMinimumSystemVersion'),
                       'bundle_id':data.get('CFBundleIdentifier'),
                       'applications_symlink':os.readlink(link),
                       'code_signature':signing,'source_signature':src_signing,
                       'visible_root_items':[app.name,'Applications'],
                       'background_folder_present':(root/'.background').is_dir(),
                       'finder_view_metadata':'PRESENT'})
        if layout:
            spec=json.loads(layout.read_text(encoding='utf-8'))
            if spec.get('bundle_filename') and spec['bundle_filename']!=app.name:
                raise RuntimeError('DMG app name disagrees with layout.json')
            if spec['app_name']!=root.name:
                raise RuntimeError(f'Volume name {root.name!r} disagrees with layout {spec["app_name"]!r}')
            result['layout_metadata']='MATCH'
        # Inspect .DS_Store icon location entries where ds_store (dmgbuild dependency) is available.
        try:
            from ds_store import DSStore
            with DSStore.open(str(root/'.DS_Store'),'r') as ds:
                seen={(entry.filename, entry.code.decode('ascii', errors='replace') if isinstance(entry.code, bytes) else str(entry.code)) for entry in ds}
            missing=[key for key in [(app.name,'Iloc'),('Applications','Iloc')] if key not in seen]
            if missing: raise RuntimeError(f'Finder icon location metadata absent: {missing}')
            result['finder_icon_metadata']='PRESENT'
        except ImportError:
            result['finder_icon_metadata']='NOT_CHECKED (install ds_store)'
        if capture:
            if not shutil.which('screencapture'):
                result['screenshot']='FAILED (screencapture missing)'
            else:
                openproc=command(['open','-a','Finder',str(root)],timeout=30)
                if openproc.returncode:
                    result['screenshot']='FAILED (Finder did not open)'
                else:
                    import time
                    time.sleep(2.0)
                    command(['osascript','-e',f'tell application "Finder" to activate'],timeout=15)
                    time.sleep(0.5)
                    capture.parent.mkdir(parents=True,exist_ok=True)
                    image=command(['screencapture','-x',str(capture)],timeout=40)
                    result['screenshot']=str(capture) if image.returncode==0 and capture.exists() else 'FAILED'
            result['finder_visual']='PENDING_HUMAN_OR_AGENT_IMAGE_REVIEW'
        result['structure']='PASS'
    finally:
        detach_target=str(root) if root else (devices[-1] if devices else None)
        if detach_target:
            import time
            detached=None
            for attempt in range(3):
                cmd_args=['hdiutil','detach',detach_target] if attempt<2 else ['hdiutil','detach','-force',detach_target]
                detached=command(cmd_args,timeout=120)
                if detached.returncode==0:
                    break
                time.sleep(2.0)
            result['detached']='PASS' if (detached and detached.returncode==0) else 'FAIL'
        else:result['detached']='NOT_CHECKED'
    return result


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('dmg',type=Path)
    ap.add_argument('--layout',type=Path,help='Path to generated layout.json')
    ap.add_argument('--capture',type=Path,help='Full-screen screenshot, GUI session required')
    ap.add_argument('--source-app',type=Path)
    args=ap.parse_args()
    try:
        r=verify(args.dmg,args.layout,args.capture,args.source_app)
        print(json.dumps(r,indent=2,ensure_ascii=False))
        # A structural PASS does not imply visual acceptance, signing or notarization.
        if r['structure']!='PASS' or r['detached']!='PASS' or r['hdiutil_verify']!='PASS':sys.exit(2)
    except Exception as e:
        print(f'FAIL: {e}',file=sys.stderr)
        sys.exit(2)

if __name__=='__main__':main()
