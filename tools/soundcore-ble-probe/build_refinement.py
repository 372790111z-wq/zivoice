#!/usr/bin/env python3
"""Build a separate entry point against unchanged production refinement code."""
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess

ROOT=Path(__file__).resolve().parents[2]
OUT=ROOT/'build/soundcore-complete-pipeline/ProbeRefinement.app'
SOURCES=sorted(p for p in (ROOT/'native').glob('*.swift') if p.name!='main.swift')
ENTRY=Path(__file__).with_name('RefinementWorker.swift')
def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()
def main():
    macos=OUT/'Contents/MacOS';macos.mkdir(parents=True,exist_ok=True)
    OUT.parent.chmod(0o700)
    source_hashes={str(p.relative_to(ROOT)):sha(p) for p in SOURCES+[ENTRY]}
    command=['/usr/bin/xcrun','swiftc','-swift-version','5','-O','-module-name','ZiVoiceBLETextProbe',
             '-target','arm64-apple-macosx27.0',*[str(p) for p in SOURCES],str(ENTRY),'-o',str(macos/'ProbeRefinement')]
    for framework in ('AppKit','WebKit','AVFoundation','Speech','CoreAudio','Security','ServiceManagement'):
        command+=['-framework',framework]
    subprocess.run(command,check=True)
    runtime=Path.home()/'Applications/ZiVoice.app/Contents/MacOS/llama-server'
    # Existing bundled runtime only; no package installation or source upgrade.
    runtime_hash=sha(runtime);shutil.copy2(runtime,macos/'llama-server')
    assert sha(macos/'llama-server')==runtime_hash
    (OUT/'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier':'local.zivoice.ble-refinement-probe','CFBundleExecutable':'ProbeRefinement',
        'CFBundleName':'BLE Refinement Probe','CFBundlePackageType':'APPL','CFBundleVersion':'1','LSUIElement':True}))
    subprocess.run(['/usr/bin/codesign','--force','--sign','-',str(OUT)],check=True)
    subprocess.run(['/usr/bin/codesign','--verify','--strict',str(OUT)],check=True)
    assert source_hashes=={str(p.relative_to(ROOT)):sha(p) for p in SOURCES+[ENTRY]}
    (OUT.parent/'refinement-build.json').write_text(json.dumps({'sources':source_hashes,'runtime_sha256':runtime_hash,
        'helper_sha256':sha(macos/'ProbeRefinement'),'production_main_excluded':True},indent=2))
    print(OUT)
if __name__=='__main__':main()
