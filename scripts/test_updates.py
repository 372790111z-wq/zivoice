"""No UI, network, real profile, or process termination in these update fixtures."""
import copy
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "native"))
import update_worker as worker

OLD = ("202612211644", "0.1.4")
NEW = ("202612211800", "0.1.5")
TAG = "zivoice-daily-" + NEW[0]
FILE = f"ZiVoice-{NEW[1]}-{NEW[0]}-arm64.dmg"
DATA = b"sample dmg"
SAMPLE = dict(draft=False, prerelease=False, tag_name=TAG, body="更新说明",
              assets=[dict(name=FILE, size=len(DATA), state="uploaded",
                           browser_download_url=f"https://github.com/{worker.REPO}/releases/download/{TAG}/{FILE}",
                           digest="sha256:" + hashlib.sha256(DATA).hexdigest())])


class TestMigration(unittest.TestCase):
    def test_rollback_keeps_new_history_and_pauses_owner(self):
        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            db = base / "profile-v1.sqlite3"
            old = base / "state.json"
            old.write_bytes(b"original")
            original = old.stat().st_ino
            conn = sqlite3.connect(db)
            conn.executescript("create table profile(id,body);create table history(id,position,body);")
            header = dict(records=[], terms=[], preferences={}, syncLedger="cA==", inactiveProfile="YQ==")
            conn.execute("insert into profile values(1,?)", (json.dumps(header),))
            for pos in range(3):
                conn.execute("insert into history values(?,?,?)", (str(pos),pos,json.dumps(dict(id=str(pos)))))
            conn.commit()
            conn.close()
            backup = worker.legacy_profile(base)
            legacy = json.loads(old.read_text())
            self.assertEqual([r["id"] for r in legacy["records"]], ["2","1","0"])
            self.assertFalse(db.exists())
            self.assertNotIn("syncLedger",legacy)
            self.assertNotIn("inactiveProfile",legacy)
            self.assertEqual(json.loads((base/".sync-resume-v1").read_text())["syncLedger"],"cA==")
            worker.restore_profile(backup)
            self.assertTrue(db.exists())
            self.assertEqual(old.stat().st_ino, original)
            self.assertFalse((base/".sync-resume-v1").exists())
            self.assertEqual(old.read_bytes(),b"original")
            db.write_bytes(b"broken")
            with self.assertRaises(sqlite3.DatabaseError):
                worker.legacy_profile(base)
            self.assertEqual(old.read_bytes(),b"original")


class TestRelease(unittest.TestCase):
    def test_public_attachment_no_api(self):
        with patch.object(worker, "fetch", return_value=io.BytesIO(json.dumps(SAMPLE).encode())) as request:
            self.assertEqual(worker.latest()["build"], NEW[0])
            request.assert_called_once_with(worker.FEED)

    def test_old_release_without_attachment(self):
        missing = worker.urllib.error.HTTPError(worker.FEED, 404, "missing", {}, None)
        with patch.object(worker, "fetch", side_effect=[missing, io.BytesIO(json.dumps(SAMPLE).encode())]) as request:
            self.assertEqual(worker.latest()["build"], NEW[0])
            self.assertEqual(request.call_args.args[0], worker.API)

    def test_malformed_manifest_stops(self):
        with patch.object(worker, "fetch", return_value=io.BytesIO(b"invalid")) as request:
            with self.assertRaises(ValueError):
                worker.latest()
            request.assert_called_once_with(worker.FEED)

    def test_release(self):
        result = worker.parse_release(SAMPLE)
        self.assertEqual((result["build"], result["version"]), NEW)

    def test_invalid_metadata(self):
        for change in (dict(draft=True), dict(prerelease=True), dict(tag_name="../other"),
                       dict(assets=[]), dict(assets=SAMPLE["assets"] * 2)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                worker.parse_release(dict(SAMPLE, **change))
        for change in (dict(name="../file"), dict(size=True), dict(size=worker.MAX_BYTES+1),
                       dict(browser_download_url="https://example.com/"), dict(state="new"), dict(digest="")):
            entry = copy.deepcopy(SAMPLE)
            entry["assets"][0].update(change)
            with self.subTest(change=change), self.assertRaises(ValueError):
                worker.parse_release(entry)

    def test_redirect(self):
        for url in ("http://github.com/", "https://github.com.evil.invalid/", "https://example.invalid@github.com/"):
            with self.assertRaises(ValueError):
                worker.Redirect().redirect_request(None, None, 302, "", {}, url)

    def test_digest(self):
        result = worker.parse_release(SAMPLE)
        with tempfile.TemporaryDirectory() as d:
            worker.download(io.BytesIO(DATA), result, Path(d) / "good")
            for i, data in enumerate([b"", DATA[:-1], DATA + b"?", b"!" * len(DATA)]):
                with self.assertRaises(ValueError):
                    worker.download(io.BytesIO(data), result, Path(d) / str(i))


class TestProgress(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "staging").mkdir()
        self.image = self.root / "staging" / "download.dmg"
        self.release = worker.parse_release(SAMPLE)
        self.partial = self.root / ("download-" + self.release["digest"] + ".part")
        self.events = []

    def fetch(self, data, status, span=None):
        stream = io.BytesIO(data)
        stream.status = status
        stream.headers = {"Content-Range": span}
        with patch.object(worker, "fetch", return_value=stream) as request:
            worker.retrieve(self.release, self.image, lambda *args: self.events.append(args))
            return request

    def test_resume_real_byte_counts(self):
        self.partial.write_bytes(DATA[:3])
        request = self.fetch(DATA[3:], 206, "bytes 3-9/10")
        request.assert_called_once_with(self.release["url"], 3)
        self.assertEqual(self.events[0], ("download", 3, 10, 0))
        self.assertEqual(self.events[-2][:3], ("download", 10, 10))
        self.assertEqual(self.events[-1], ("verify", 10, 10, 0))
        self.assertEqual(self.image.read_bytes(), DATA)
        self.assertFalse(self.partial.exists())

    def test_ignored_range_restarts(self):
        self.partial.write_bytes(b"bad")
        self.fetch(DATA, 200)
        self.assertEqual(self.events[0][1], 0)
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_range_conflict(self):
        self.partial.write_bytes(DATA[:3])
        with self.assertRaises(ValueError):
            self.fetch(DATA[3:], 206, "bytes 2-9/10")
        self.assertFalse(self.partial.exists() or self.image.exists())

    def test_bad_prefix_does_not_pass(self):
        self.partial.write_bytes(b"bad")
        with self.assertRaises(ValueError):
            self.fetch(DATA[3:], 206, "bytes 3-9/10")
        self.assertFalse(self.partial.exists() or self.image.exists())

    def test_network_failure_keeps_bytes(self):
        class Interrupted(io.BytesIO):
            def read(self, size=-1):
                if self.tell():
                    raise ConnectionError()
                return super().read(3)
        stream = Interrupted(DATA)
        stream.status = 200
        with patch.object(worker, "fetch", return_value=stream), self.assertRaises(ConnectionError):
            worker.retrieve(self.release, self.image, lambda *args: None)
        self.assertEqual(self.partial.read_bytes(), DATA[:3])
        self.fetch(DATA[3:], 206, "bytes 3-9/10")
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_cancel_never_stages(self):
        def cancel(*args):
            raise InterruptedError()
        stream = io.BytesIO(DATA)
        stream.status = 200
        with patch.object(worker, "fetch", return_value=stream), patch.object(worker, "run") as run:
            with self.assertRaises(InterruptedError):
                worker.stage(self.release, self.image.parent, cancel)
            run.assert_not_called()
        self.assertFalse(self.image.exists())

    def test_partial_link_is_refused(self):
        p = self.root / "unrelated"
        p.write_bytes(b"private")
        self.partial.symlink_to(p)
        with self.assertRaises(ValueError):
            self.fetch(DATA, 200)
        self.assertEqual(p.read_bytes(), b"private")


class TestSwitch(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.root = Path(storage.name)
        self.app, self.previous, self.new = [self.root / x for x in ("ZiVoice.app", "Previous.app", "download.app")]
        self.app.write_text(OLD[0])
        self.new.write_text(NEW[0])
        self.profile = self.root / "profile"
        self.profile.write_text("untouched")
        def swap(a, b):
            x, y = a.read_text(), b.read_text()
            a.write_text(y)
            b.write_text(x)
        for method, side in (("identity", lambda f: OLD if f.read_text() == OLD[0] else NEW),
                             ("running", lambda app: False), ("exchange", swap), ("boot", lambda *_: None)):
            mock = patch.object(worker, method, side_effect=side)
            setattr(self, method, mock.start())
            self.addCleanup(mock.stop)

    def update(self):
        worker.activate(self.app, self.new, self.root, self.previous, OLD, NEW)

    def tearDown(self):
        self.assertEqual(self.profile.read_text(), "untouched")

    def test_roundtrip(self):
        self.update()
        self.assertEqual(self.previous.read_text(), OLD[0])
        worker.activate(self.app, self.previous, self.root, self.previous, NEW, OLD)
        self.assertEqual(self.app.read_text(), OLD[0])

    def test_boot_failure(self):
        self.boot.side_effect = [RuntimeError(), None]
        with self.assertRaises(RuntimeError):
            self.update()
        self.assertEqual(self.app.read_text(), OLD[0])
        self.assertEqual(self.boot.call_count, 2)

    def test_boot_failure_keeps_earlier_version(self):
        self.previous.write_text("earlier")
        self.boot.side_effect = [RuntimeError(), None]
        with self.assertRaises(RuntimeError):
            self.update()
        self.assertEqual(self.previous.read_text(), "earlier")
        self.assertEqual(self.app.read_text(), OLD[0])

    def test_exchange_error_keeps_earlier_version(self):
        self.previous.write_text("earlier")
        self.exchange.side_effect = OSError()
        with self.assertRaises(OSError):
            self.update()
        self.assertEqual(self.previous.read_text(), "earlier")
        self.assertEqual(self.app.read_text(), OLD[0])

    def test_no_swap_while_live(self):
        self.running.side_effect = lambda _: True
        with self.assertRaises(ValueError):
            self.update()
        self.exchange.assert_not_called()

    def test_do_not_interrupt_active_app(self):
        self.running.side_effect = [False, True]
        self.boot.side_effect = RuntimeError()
        with self.assertRaises(RuntimeError):
            self.update()
        self.assertEqual(self.exchange.call_count, 1)
        self.assertEqual(self.previous.read_text(), OLD[0])

    def test_version_changed(self):
        self.new.write_text(OLD[0])
        with self.assertRaises(ValueError):
            self.update()
        self.exchange.assert_not_called()


if __name__ == "__main__":
    unittest.main()
