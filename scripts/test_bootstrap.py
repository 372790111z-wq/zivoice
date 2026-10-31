"""First-run child contract tests. Tiny local fixtures, actual locked interpreter; no network."""
import fcntl, hashlib, json, os, shutil, subprocess, sys, tempfile, unittest
from pathlib import Path

REPO=Path(__file__).resolve().parents[1]
class BootstrapChecks(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='ZiVoice bootstrap ');self.root=Path(self.temp.name);self.bundle=self.root/'包 含空格';self.bundle.mkdir();self.data=self.root/'独立 数据'
        for source,name in [('native/bootstrap_worker.py','bootstrap_worker.py'),('scripts/install_support.py','install_support.py'),('install/asr-requirements.lock','asr-requirements.lock')]:shutil.copy2(REPO/source,self.bundle/name)
        self.body=b'public fixture';self.entries=[]
        for i in range(11):
            name=f'fixture-{i}.bin';self.entries.append({'path':name,'bytes':len(self.body),'sha256':hashlib.sha256(self.body).hexdigest(),'url':'https://huggingface.co/fixture/fixture/resolve/'+'a'*40+'/'+name})
        self.manifest=self.bundle/'models.lock.json';self.write_manifest()
    def tearDown(self):self.temp.cleanup()
    def write_manifest(self):self.manifest.write_text(json.dumps({'schema':1,'assets':self.entries}))
    def seed(self):
        (self.data/'Models').mkdir(parents=True)
        for e in self.entries:(self.data/'Models'/e['path']).write_bytes(self.body)
    def run_child(self,parent=None):
        p=subprocess.run([sys.executable,'-I','-B','-u',str(self.bundle/'bootstrap_worker.py'),str(self.manifest),str(self.data),str(os.getpid() if parent is None else parent)],capture_output=True,text=True,timeout=30)
        self.assertEqual(p.stderr,'');return p,[json.loads(x) for x in p.stdout.splitlines()]
    def test_verified_cache_hits_do_not_download_or_modify(self):
        self.seed();before={p.name:p.stat().st_mtime_ns for p in (self.data/'Models').iterdir()};p,events=self.run_child()
        self.assertEqual(p.returncode,0);self.assertEqual(events[-1]['phase'],'files_ready');self.assertEqual(events[-1]['downloaded'],14*11)
        self.assertNotIn('downloading',[e['phase'] for e in events]);self.assertEqual(before,{p.name:p.stat().st_mtime_ns for p in (self.data/'Models').iterdir()})
    def test_existing_corruption_is_preserved_and_stops(self):
        self.seed();bad=self.data/'Models'/self.entries[3]['path'];bad.write_bytes(b'unknown user content');p,events=self.run_child()
        self.assertEqual(p.returncode,3);self.assertEqual(events[-1]['code'],'existing');self.assertEqual(bad.read_bytes(),b'unknown user content')
    def test_duplicate_manifest_is_rejected_before_writes(self):
        self.entries[-1]=self.entries[0];self.write_manifest();p,events=self.run_child()
        self.assertEqual(p.returncode,3);self.assertEqual(events[-1]['code'],'manifest');self.assertFalse(self.data.exists())
    def test_traversal_cannot_escape_managed_directory(self):
        self.entries[0]['path']='../escape';self.write_manifest();p,events=self.run_child()
        self.assertEqual(p.returncode,3);self.assertEqual(events[-1]['phase'],'error');self.assertFalse(self.data.exists());self.assertFalse((self.root/'escape').exists())
    def test_model_symlink_is_never_followed(self):
        self.seed();p=self.data/'Models'/self.entries[0]['path'];p.unlink();outside=self.root/'preserved';outside.write_bytes(self.body);p.symlink_to(outside)
        result,events=self.run_child();self.assertEqual(result.returncode,3);self.assertEqual(events[-1]['phase'],'error');self.assertEqual(outside.read_bytes(),self.body);self.assertTrue(p.is_symlink())
    def test_two_processes_do_not_prepare_same_directory(self):
        self.seed();runtimes=self.data/'Runtimes';runtimes.mkdir()
        with (runtimes/'install.lock').open('w') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);p,events=self.run_child();self.assertEqual(p.returncode,3);self.assertEqual(events[-1]['code'],'busy')
    def test_wrong_parent_cannot_start_child(self):
        p,events=self.run_child(parent=1);self.assertEqual(p.returncode,2);self.assertFalse(events);self.assertFalse(self.data.exists())

if __name__=='__main__':unittest.main()
