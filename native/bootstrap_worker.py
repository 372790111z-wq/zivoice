"""Owned model-preparation child. Public immutable downloads only; no app state/keys/audio."""
from pathlib import Path
import errno, hashlib, importlib.metadata, importlib.util, json, os, re, shutil, signal, sys, threading, time

def emit(**value):
    print(json.dumps(value,ensure_ascii=False,separators=(',',':')),flush=True)

class Paused(Exception): pass

def main():
    if len(sys.argv)!=4:return 2
    manifest,root,parent=Path(sys.argv[1]),Path(sys.argv[2]),int(sys.argv[3])
    if not root.is_absolute() or parent<=1 or os.getppid()!=parent:return 2
    def monitor():
        while os.getppid()==parent:time.sleep(.25)
        os._exit(0)
    threading.Thread(target=monitor,daemon=True).start()
    def pause(*_):raise Paused()
    signal.signal(signal.SIGTERM,pause)
    spec=importlib.util.spec_from_file_location('zivoice_install_support',Path(__file__).with_name('install_support.py'))
    support=importlib.util.module_from_spec(spec);spec.loader.exec_module(support)
    stage="runtime"
    try:
        # This runtime uses the native macOS trust store, not the build machine's CA path.
        import truststore
        truststore.inject_into_ssl()
        expected=support.requirements(Path(__file__).with_name('asr-requirements.lock'))
        if sys.version_info[:2]!=(3,12) or any(importlib.metadata.version(k)!=v for k,v in expected.items()):
            raise support.InstallError('runtime')
        value=json.loads(manifest.read_text());entries=value.get('assets',[])
        if value.get('schema')!=1 or len(entries)!=11:raise support.InstallError('manifest')
        names=set()
        for entry in entries:
            support.validate_entry(entry)
            if entry['path'] in names or not re.search(r'/resolve/[a-f0-9]{40}/',entry['url']):raise support.InstallError('manifest')
            names.add(entry['path'])
        stage="network"
        total=sum(e['bytes'] for e in entries);done=0
        emit(phase='checking',total=total,downloaded=0)
        with support.install_lock(root):
            pending=[]
            for e in entries:
                target=support.managed(root,'Models/'+e['path'])
                if target.exists() or target.is_symlink():
                    if not support.valid_asset(target,e):raise support.InstallError('existing')
                    done+=e['bytes']
                else:pending.append(e)
            need=sum(e['bytes'] for e in pending)+max([e['bytes'] for e in pending] or [0])+512*1024*1024
            if pending and shutil.disk_usage(root).free<need:
                emit(phase='error',code='space',requiredBytes=need);return 3
            for e in pending:
                emit(phase='downloading',total=total,downloaded=done,file=e['path'])
                last=[0.0]
                def progress(offset,length):
                    if time.monotonic()-last[0]>.15 or offset==length:
                        emit(phase='verifying' if offset==length else 'downloading',total=total,downloaded=done+offset,file=e['path']);last[0]=time.monotonic()
                support.download(e,support.managed(root,'Models/'+e['path']),progress=progress)
                done+=e['bytes']
                emit(phase='verifying',total=total,downloaded=done,file=e['path'])
            emit(phase='files_ready',total=total,downloaded=total)
        return 0
    except Paused:
        emit(phase='paused');return 0
    except Exception as error:
        # Never emit URLs, paths, tokens or exception strings from remote responses.
        code='existing' if isinstance(error,support.InstallError) and str(error)=='existing' else stage
        if isinstance(error,support.InstallError) and str(error) in ['runtime','manifest']:code=str(error)
        if isinstance(error,support.InstallError) and 'SHA256' in str(error):code='integrity'
        if isinstance(error,support.InstallError) and 'Another ZiVoice' in str(error):code='busy'
        if isinstance(error,OSError) and error.errno==errno.ENOSPC:code='space'
        emit(phase='error',code=code);return 3

if __name__=='__main__':sys.exit(main())
