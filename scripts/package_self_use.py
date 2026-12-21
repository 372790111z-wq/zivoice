#!/usr/bin/env python3
"""Maintainer-only self-use DMG builder. No target-machine package manager or compiler."""
import argparse, json, os, shutil, struct, subprocess, sys, tarfile, tempfile, urllib.request
from pathlib import Path
from install_support import InstallError, digest, requirements, valid_asset
import build_mac

REPO=Path(__file__).resolve().parents[1]
MACHO={b'\xcf\xfa\xed\xfe',b'\xfe\xed\xfa\xcf',b'\xca\xfe\xba\xbe',b'\xbe\xba\xfe\xca'}

def machos(root):
    for p in sorted(root.rglob('*'),key=lambda p:len(p.parts),reverse=True):
        if p.is_file() and not p.is_symlink():
            with p.open('rb') as f: magic=f.read(4)
            if magic in MACHO:yield p

def audit(path,root):
    removed=[]
    identity=subprocess.check_output(['/usr/bin/otool','-arch','arm64','-D',str(path)],text=True).splitlines()[1:]
    if identity and len(identity)==1 and not identity[0].strip().startswith(('@rpath/','@loader_path/','/usr/lib/','/System/Library/')):
        old=identity[0].strip()
        subprocess.run(['/usr/bin/install_name_tool','-id','@rpath/'+path.name,str(path)],check=True)
        removed.append('LC_ID_DYLIB '+old)
    archs=subprocess.check_output(['/usr/bin/lipo','-archs',str(path)],text=True).split()
    if 'arm64' not in archs:raise InstallError('Missing arm64 runtime: '+str(path))
    lines=subprocess.check_output(['/usr/bin/otool','-arch','arm64','-L',str(path)],text=True).splitlines()[1:]
    for line in lines:
        dep=line.strip().split(' (',1)[0]
        if dep.startswith(('/usr/lib/','/System/Library/','@rpath/','@loader_path/','@executable_path/')):continue
        raise InstallError('Nonportable dynamic dependency: '+dep)
    # Absolute LC_RPATH is also a dependency, even when otool -L looks clean.
    load=subprocess.check_output(['/usr/bin/otool','-arch','arm64','-l',str(path)],text=True).splitlines()
    for i,line in enumerate(load):
        if line.strip()=='cmd LC_RPATH':
            value=load[i+2].strip().split('path ',1)[-1].split(' (offset',1)[0]
            if value.startswith('/') and not value.startswith(('/usr/lib/','/System/Library/')):
                deps=[x.strip().split(' (',1)[0] for x in lines if x.strip()]
                if path.name!='_fblas.cpython-312-darwin.so' or not value.startswith('/opt/homebrew/Cellar/gcc@13/') or any(not x.startswith(('/usr/lib/','/System/Library/')) for x in deps):raise InstallError('Absolute runtime search path: '+value)
                subprocess.run(['/usr/bin/install_name_tool','-delete_rpath',value,str(path)],check=True)
                removed.append(value)
    return removed

def prepare_python(work,wheels):
    lock=json.loads((REPO/'install/python-standalone.lock.json').read_text())
    archive=work/'python.tar.gz'
    if not valid_asset(archive,lock):
        if archive.exists():raise InstallError('Existing Python archive differs from lock; preserved')
        partial=work/'python.tar.gz.partial'
        if partial.exists():raise InstallError('Existing Python partial preserved; use another candidate directory')
        with urllib.request.urlopen(lock['url'],timeout=60) as response,partial.open('xb') as target:
            shutil.copyfileobj(response,target,1024*1024)
        if not valid_asset(partial,lock):raise InstallError('Standalone Python size/SHA256 mismatch')
        partial.rename(archive)
    # Always reconstruct from the hash-verified distribution and wheels. Installed metadata
    # alone cannot prove that a previous candidate tree has not drifted.
    source=Path(tempfile.mkdtemp(prefix='python-clean-',dir=work))
    with tarfile.open(archive) as tar:tar.extractall(source,filter='data')
    marker=source/'preparation.json'
    contract={'python':lock['sha256'],'requirements':digest(REPO/'install/asr-requirements.lock')}
    python=source/'python/bin/python3.12'
    subprocess.run([str(python),'-I','-B','-m','pip','install','--no-index','--find-links',str(wheels),'--no-deps','--require-hashes','-r',str(REPO/'install/asr-requirements.lock')],check=True)
    expected=requirements(REPO/'install/asr-requirements.lock')
    check='import importlib.metadata as m,json,sys; e=json.loads(sys.argv[1]); assert sys.version_info[:3]==(3,12,16); assert all(m.version(k)==v for k,v in e.items())'
    subprocess.run([str(python),'-I','-B','-c',check,json.dumps(expected)],check=True)
    marker.write_text(json.dumps(contract,indent=2)+'\n')
    return source/'python'

def package(args):
    import plistlib
    work=args.work.expanduser().resolve();work.mkdir(parents=True,exist_ok=True)
    tree=prepare_python(work,args.wheels.resolve())
    identity=build_mac.signing_identity(args.signing_identity)
    base=work/'base/ZiVoice.app'
    if not args.reuse_base:build_mac.build(argparse.Namespace(data_dir=args.data_dir.resolve(),output=base,signing_identity=identity,check=False))
    elif json.loads((base/'Contents/Resources/build-manifest.json').read_text())['sourceSHA256']!=build_mac.sources(REPO):raise InstallError('Base app is stale')
    app=work/'候选安装/ZiVoice.app'
    if app.exists():raise InstallError('Candidate app exists; choose a new work directory or preserve it under another name first')
    app.parent.mkdir(exist_ok=True)
    shutil.copytree(base,app,symlinks=True)
    resources=app/'Contents/Resources'
    shutil.copytree(tree,resources/'Python',symlinks=True,ignore=shutil.ignore_patterns('__pycache__','*.pyc'))
    shutil.copy2(REPO/'install/python-standalone.lock.json',resources/'python-standalone.lock.json')
    for p in resources.rglob('*'):
        if p.is_symlink() and not p.resolve().is_relative_to(resources.resolve()):raise InstallError('Escaping bundled symlink: '+str(p))
    for script in (resources/'Python/bin').iterdir():
        if script.is_file() and not script.is_symlink():
            content=script.read_bytes()
            if content.startswith(b'#!/') and content.splitlines()[0].endswith(b'/python3.12'):
                script.write_bytes(b'#!/usr/bin/env python3\n'+content.split(b'\n',1)[1])
    binaries=list(machos(resources/'Python'))
    normalizations=[]
    for p in binaries:
        before=digest(p);removed=audit(p,resources)
        if removed:normalizations.append({"path":str(p.relative_to(resources)),"beforeSHA256":before,"removedUnusedRPaths":removed})
        subprocess.run(['/usr/bin/codesign','--force','--sign',identity,'--timestamp=none',str(p)],check=True,stdout=subprocess.DEVNULL)
    files={}
    paths=list((resources/'Python').rglob('*'))+[resources/n for n in ('bootstrap_worker.py','update_worker.py','install_support.py','qwen_asr_worker.py','models.lock.json','asr-requirements.lock','python-standalone.lock.json')]
    for p in paths:
        if p.is_file() and not p.is_symlink():files[str(p.relative_to(resources))]={'bytes':p.stat().st_size,'sha256':digest(p)}
    manifest={'schema':1,'python':json.loads((REPO/'install/python-standalone.lock.json').read_text()),'files':files,'links':{str(p.relative_to(resources)):os.readlink(p) for p in (resources/'Python').rglob('*') if p.is_symlink()},'machoCount':len(binaries),'normalizations':normalizations,'requirementsSHA256':digest(REPO/'install/asr-requirements.lock'),'scope':'Self-use local signature, not Developer ID or notarized'}
    (resources/'self-use-runtime.json').write_text(json.dumps(manifest,indent=2,sort_keys=True)+'\n')
    subprocess.run(['/usr/bin/codesign','--force','--sign',identity,'--identifier','com.zivoice.desktop','--timestamp=none',str(app)],check=True)
    subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(app)],check=True)
    # Final image contains an ordinary Applications alias; it never runs an install script.
    staging=work/'image';staging.mkdir()
    (staging/'Applications').symlink_to('/Applications',target_is_directory=True)
    shutil.copytree(app,staging/'ZiVoice.app',symlinks=True)
    (staging/'开始使用.txt').write_text('ZiVoice 自用测试版（Apple Silicon / macOS 27）\n\n1. 将 ZiVoice 拖入 Applications，弹出磁盘镜像后从应用程序打开。\n2. 这是未公证的自用包。首次安全提示请按系统设置的“隐私与安全性 → 仍要打开”亲自确认。无需关闭系统安全功能。\n3. 应用自带运行环境，首次自动下载并校验约3.51GB模型。网络中断可重试，关闭窗口可后台继续。\n4. 按应用引导亲自允许麦克风、辅助功能、输入监控。\n5. 点击目标输入框，用 Fn 开始/结束录音；设置中可改快捷键。识别和完整整理在本机完成，无需API Key。\n\n现有配置不会自动覆盖。模型存放在 ~/Library/Application Support/ZiVoice/Models。安装与目标设备验收说明见源码 docs/INSTALL-MAC.md。\n',encoding='utf-8')
    info=plistlib.loads((app/'Contents/Info.plist').read_bytes())
    dmg=work/f"ZiVoice-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}-arm64.dmg"
    subprocess.run(['/usr/bin/hdiutil','create','-volname','ZiVoice 自用测试版','-srcfolder',str(staging),'-format','ULMO','-o',str(dmg)],check=True)
    report={'app':str(app),'appBytes':sum(p.stat().st_size for p in app.rglob('*') if p.is_file() and not p.is_symlink()),'dmg':str(dmg),'dmgBytes':dmg.stat().st_size,'dmgSHA256':digest(dmg),'runtimeFiles':len(files),'pythonMachO':len(binaries),'modelsBundled':False,'modelsDownloadBytes':sum(e['bytes'] for e in json.loads((REPO/'install/models.lock.json').read_text())['assets'])}
    (work/'package-report.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2))

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--work',type=Path,required=True);p.add_argument('--data-dir',type=Path,required=True);p.add_argument('--wheels',type=Path,required=True);p.add_argument('--signing-identity',required=True);p.add_argument('--reuse-base',action='store_true');a=p.parse_args()
    try:package(a)
    except (InstallError,subprocess.CalledProcessError) as e:print('Package failed: '+str(e),file=sys.stderr);sys.exit(1)
