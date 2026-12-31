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


class TestTransport(unittest.TestCase):
    def test_headers_on_redirect_and_fallback(self):
        # Exercise urllib and http.client to the wire, without any network access.
        from types import SimpleNamespace
        for compatibility, expected in [(False, b"keep-alive"), (True, b"close")]:
            requests = []
            replies = iter([
                b"HTTP/1.1 302 Found\r\nContent-Length: 0\r\n"
                b"Location: https://release-assets.githubusercontent.com/file\r\n\r\n",
                b"HTTP/1.1 206 Partial Content\r\nContent-Length: 3\r\n\r\nend"
            ])

            class Socket:
                def sendall(self, value):
                    requests.append(value)

                def makefile(self, *args):
                    return io.BytesIO(next(replies))

                def close(self):
                    pass

            def connect(connection):
                connection.sock = Socket()

            fake = SimpleNamespace(inject_into_ssl=lambda: None)
            with patch.dict(sys.modules, truststore=fake), \
                    patch.object(worker.urllib.request, "getproxies", return_value={}), \
                    patch.object(worker.http.client.HTTPSConnection, "connect", connect):
                with worker.fetch(worker.FEED, 7, compat=compatibility) as response:
                    self.assertEqual(response.read(), b"end")
            self.assertEqual(len(requests), 2)
            for raw in requests:
                self.assertEqual(raw.lower().count(b"\r\nconnection:"), 1)
                self.assertIn(b"\r\nConnection: " + expected + b"\r\n", raw)
                self.assertIn(b"\r\nRange: bytes=7-\r\n", raw)

    def test_manifest_transport_retries_once(self):
        short = io.BytesIO(b'{"tag')
        short.length = 20
        for fault in [short, TimeoutError(), worker.http.client.IncompleteRead(b"")]:
            good = io.BytesIO(json.dumps(SAMPLE).encode())
            with patch.object(worker, "fetch", side_effect=[fault, good]) as get:
                self.assertEqual(worker.latest()["build"], NEW[0])
                self.assertEqual([c.kwargs["compat"] for c in get.call_args_list], [False, True])
                self.assertTrue(good.closed)

    def test_manifest_failure_bound_and_certificate(self):
        with patch.object(worker, "fetch", side_effect=TimeoutError()) as get:
            with self.assertRaises(worker.TransferInterrupted) as err:
                worker.latest()
            self.assertIn("超时", worker.error_message(err.exception))
            self.assertEqual(get.call_count, 2)
        invalid = worker.urllib.error.URLError(worker.ssl.SSLCertVerificationError())
        with patch.object(worker, "fetch", side_effect=invalid) as get:
            with self.assertRaises(worker.urllib.error.URLError):
                worker.latest()
            self.assertEqual(get.call_count, 1)
            self.assertIn("证书", worker.error_message(invalid))

    def test_failure_codes_redact_urls(self):
        import syslog
        private = "https://example.invalid/file?private=value"
        for exc, message in [(worker.urllib.error.HTTPError(private, 503, private, {}, None), "503"),
                             (ConnectionResetError(private), "网络连接中断"),
                             (worker.TransferInterrupted(private), "响应提前结束"),
                             (ValueError("安装包校验失败"+private), "文件摘要不符")]:
            with patch.object(syslog, "syslog") as log:
                worker.log_failure("download", exc, False, 256)
                text = log.call_args.args[1]
                self.assertIn(message, text)
                self.assertNotIn(private, text)
                self.assertIn("bytes=256", text)
            if hasattr(exc, "close"):
                exc.close()


class TestRelease(unittest.TestCase):
    def test_public_attachment_no_api(self):
        with patch.object(worker, "fetch", return_value=io.BytesIO(json.dumps(SAMPLE).encode())) as request:
            self.assertEqual(worker.latest()["build"], NEW[0])
            request.assert_called_once_with(worker.FEED, compat=False)

    def test_old_release_without_attachment(self):
        missing = worker.urllib.error.HTTPError(worker.FEED, 404, "missing", {}, None)
        with patch.object(worker, "fetch", side_effect=[missing, io.BytesIO(json.dumps(SAMPLE).encode())]) as request:
            self.assertEqual(worker.latest()["build"], NEW[0])
            self.assertEqual(request.call_args.args[0], worker.API)

    def test_malformed_manifest_stops(self):
        with patch.object(worker, "fetch", return_value=io.BytesIO(b"invalid")) as request:
            with self.assertRaises(ValueError):
                worker.latest()
            request.assert_called_once_with(worker.FEED, compat=False)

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
        request.assert_called_once_with(self.release["url"], 3, compat=False)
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

    def exercise(self, *results, report=None):
        def fetch(url, offset=0, *, compat=False):
            self.modes.append(compat)
            self.offsets.append(offset)
            entry = next(streams)
            if isinstance(entry, Exception):
                raise entry
            return entry
        streams = iter(results)
        self.offsets = []
        self.modes = []
        with patch.object(worker, "fetch", side_effect=fetch), patch.object(worker, "wait_for_retry") as wait:
            self.wait = wait
            worker.retrieve(self.release, self.image, report or (lambda *args: self.events.append(args)))

    def response(self, start, end=None, data=DATA):
        stream = io.BytesIO(data[start:end])
        stream.status = 206 if start else 200
        stream.headers = {"Content-Range": f"bytes {start}-{len(data)-1}/{len(data)}"}
        return stream

    def test_repeated_short_responses_follow_actual_offset(self):
        data = bytes(range(256)) * 1024
        self.release.update(size=len(data), digest=hashlib.sha256(data).hexdigest())
        partial = self.root / ("download-" + self.release["digest"] + ".part")
        start = len(data) - 181215
        partial.write_bytes(data[:start])
        points = [start]
        for count in [13780, 65536, 14024, 65536, 8192]:
            points.append(points[-1]+count)
        self.exercise(*(self.response(a, b, data) for a, b in zip(points, points[1:]+[None])))
        self.assertEqual(self.offsets, points)
        self.assertEqual(self.image.read_bytes(), data)
        self.assertEqual(self.events[-1], ("verify", len(data), len(data), 0))
        self.assertFalse(partial.exists())

    def test_failover_keeps_offset_and_returns_to_primary(self):
        self.exercise(self.response(0, 3), TimeoutError(), self.response(3))
        self.assertEqual(self.offsets, [0, 3, 3])
        self.assertEqual(self.modes, [False, True, False])
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_failover_strict_range(self):
        response = self.response(3)
        response.headers["Content-Range"] = "bytes 4-9/10"
        with self.assertRaises(ValueError):
            self.exercise(self.response(0, 3), response)
        self.assertEqual(self.modes, [False, True])
        self.assertFalse(self.partial.exists() or self.image.exists())

    def test_no_progress_is_bounded_and_manual_retry_works(self):
        self.partial.write_bytes(DATA[:3])
        with self.assertRaises(ConnectionError):
            self.exercise(*(TimeoutError() for _ in range(5)))
        self.assertEqual(self.offsets, [3]*5)
        self.assertEqual(self.partial.read_bytes(), DATA[:3])
        self.assertFalse(self.image.exists())
        self.fetch(DATA[3:], 206, "bytes 3-9/10")
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_retry_then_full_response(self):
        self.exercise(self.response(0, 4), self.response(0))
        self.assertEqual(self.offsets, [0, 4])
        self.assertIn(("retry", 4, 10, 0), self.events)
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_cancel_during_backoff(self):
        def report(phase, *_):
            if phase == "retry":
                raise InterruptedError()
        with self.assertRaises(InterruptedError):
            self.exercise(self.response(0, 4), report=report)
        self.assertEqual(self.offsets, [0])
        self.assertEqual(self.partial.read_bytes(), DATA[:4])

    def test_complete_cache_is_verified_without_network(self):
        self.partial.write_bytes(DATA)
        self.exercise()
        self.assertEqual(self.offsets, [])
        self.assertEqual(self.image.read_bytes(), DATA)
        self.assertEqual(self.events, [("download", 10, 10, 0), ("verify", 10, 10, 0)])

    def test_invalid_cache_is_rejected(self):
        self.partial.write_bytes(b"x"*10)
        with self.assertRaises(ValueError):
            self.exercise()
        self.assertFalse(self.image.exists() or self.partial.exists())

    def test_reset_after_write_then_retry(self):
        class Interrupted(io.BytesIO):
            def read(self, size=-1):
                if self.tell():
                    raise ConnectionResetError()
                return super().read(3)
        stream = Interrupted(DATA)
        stream.status = 200
        self.exercise(stream, self.response(3))
        self.assertEqual(self.offsets, [0, 3])
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_read_errors_keep_only_written_bytes(self):
        for error in (worker.http.client.IncompleteRead(b"unused"), worker.ssl.SSLEOFError(),
                      worker.urllib.error.URLError(TimeoutError())):
            with self.subTest(error=error), tempfile.TemporaryDirectory(dir=self.root) as temp:
                self.image = Path(temp) / "download.dmg"
                first = self.response(0)
                with patch.object(first, "read", side_effect=[DATA[:2], error]):
                    self.exercise(first, self.response(2))
                self.assertEqual(self.offsets, [0, 2])
                self.assertEqual(self.image.read_bytes(), DATA)

    def test_failure_after_last_byte_still_verifies(self):
        first = self.response(0)
        with patch.object(first, "read", side_effect=[DATA, ConnectionResetError()]):
            self.exercise(first)
        self.assertEqual(self.offsets, [0])
        self.assertEqual(self.image.read_bytes(), DATA)
        self.assertEqual(self.events[-1][0], "verify")

    def test_digest_error_after_retry_stops(self):
        with self.assertRaises(ValueError):
            self.exercise(self.response(0, 4), self.response(4, data=b"x"*len(DATA)))
        self.assertEqual(self.offsets, [0, 4])
        self.assertFalse(self.image.exists() or self.partial.exists())

    def test_fallback_416_after_network_failure(self):
        self.partial.write_bytes(DATA[:3])
        invalid = worker.urllib.error.HTTPError("test", 416, "range", {}, None)
        self.exercise(invalid, TimeoutError(), self.response(3))
        self.assertEqual(self.offsets, [3, 0, 3])
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_416_restarts_from_zero(self):
        self.partial.write_bytes(DATA[:3])
        invalid = worker.urllib.error.HTTPError("test", 416, "range", {}, None)
        self.exercise(invalid, self.response(0))
        self.assertEqual(self.offsets, [3, 0])
        self.assertEqual(self.image.read_bytes(), DATA)

    def test_transient_then_invalid_range(self):
        response = self.response(3)
        response.headers["Content-Range"] = "bytes 2-9/10"
        self.partial.write_bytes(DATA[:3])
        with self.assertRaises(ValueError):
            self.exercise(worker.urllib.error.HTTPError("test", 503, "busy", {}, None), response)
        self.assertEqual(self.offsets, [3, 3])
        self.assertFalse(self.image.exists() or self.partial.exists())

    def test_permanent_error_and_cancel_are_not_retried(self):
        for exc in (worker.urllib.error.HTTPError("test", 403, "denied", {}, None),
                    worker.urllib.error.URLError(worker.ssl.SSLCertVerificationError()),
                    InterruptedError(), OSError(28, "disk full")):
            with self.subTest(error=exc), self.assertRaises(type(exc)):
                self.exercise(exc)
            self.assertEqual(self.offsets, [0])
            self.wait.assert_not_called()
            if hasattr(exc, "close"):
                exc.close()

    def test_report_pipe_failure_stops(self):
        def disconnected(*args):
            raise BrokenPipeError()
        with self.assertRaises(BrokenPipeError):
            self.exercise(self.response(0), report=disconnected)
        self.assertEqual(self.offsets, [0])
        self.wait.assert_not_called()

    def test_repeated_ignored_range_is_bounded(self):
        with self.assertRaises(ConnectionError):
            self.exercise(*(self.response(0, 4) for _ in range(6)))
        self.assertEqual(self.offsets, [0, 4, 4, 4, 4, 4])
        self.assertEqual([call.args[0] for call in self.wait.call_args_list], [1, 1, 2, 4, 8])
        self.assertEqual(self.partial.read_bytes(), DATA[:4])

    def test_deadline_not_extended_by_retries(self):
        with patch.object(worker, "DOWNLOAD_TIMEOUT", 1), self.assertRaises(ConnectionError):
            self.exercise(self.response(0, 3))
        self.assertEqual(self.offsets, [0])
        self.wait.assert_not_called()
        self.assertEqual(self.partial.read_bytes(), DATA[:3])

    def test_retry_cap_even_when_progressing(self):
        with patch.object(worker, "MAX_RETRIES", 2), self.assertRaises(ConnectionError):
            self.exercise(self.response(0, 1), self.response(1, 2), self.response(2, 3))
        self.assertEqual(self.offsets, [0, 1, 2])
        self.assertEqual(self.partial.read_bytes(), DATA[:3])

    def test_cancel_pipe_interrupts_wait(self):
        with patch.object(worker.select, "select", return_value=([object()], [], [])):
            with self.assertRaises(InterruptedError):
                worker.wait_for_retry(8, worker.progress)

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


class TestBoot(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory()
        self.addCleanup(storage.cleanup)
        self.root = Path(storage.name)
        self.app = self.root / "ZiVoice.app"

    def launch(self, receipt, *, alive=True, recovery=False, ready_at=None):
        def start(*args):
            self.assertEqual(args[-1], "--quiet-upgrade")
            self.assertIn("ZIVOICE_UPDATE_HANDOFF=" + ("recover" if recovery else "switch"), args)
            self.assertNotIn("ZIVOICE_CONFIRM_SAVED_LOGIN", str(args))
            self.log = args[args.index("--stderr")+1]
            self.log.write_bytes(receipt)

        def tick(_):
            self.ticks += 1
            if self.ticks == ready_at:
                with self.log.open("ab") as stream:
                    stream.write(b"ZiVoiceReady input=true music=true daily=true\n")

        self.ticks = 0
        with patch.object(worker, "run", side_effect=start), patch.object(worker, "running", return_value=alive), \
             patch.object(worker.time, "sleep", side_effect=tick):
            worker.boot(self.app, self.root, recovery)

    def test_silent_success(self):
        self.launch(b"", ready_at=2)
        self.assertEqual(self.ticks, 2)

    def test_wait_for_permission_only(self):
        self.launch(b"ZiVoiceWaiting loginPermission\n", ready_at=315)
        self.assertEqual(self.ticks, 315)
        for receipt, recovery in [(b"", False), (b"ZiVoiceWaiting loginPermission\n", True)]:
            with self.assertRaisesRegex(worker.BootFailure, "超时"):
                self.launch(receipt, recovery=recovery, ready_at=126)
            self.assertEqual(self.ticks, 120)

    def test_bound_and_no_partial_or_dead_ready(self):
        with self.assertRaisesRegex(worker.BootFailure, "超时"):
            self.launch(b"ZiVoiceWaiting loginPermission\nZiVoiceReady input=true\n")
        self.assertEqual(self.ticks, 370)
        with self.assertRaisesRegex(worker.BootFailure, "退出"):
            self.launch(b"ZiVoiceReady input=true music=true daily=true\n", alive=False)

    def test_closed_and_sanitized_diagnostics(self):
        for code, reason in worker.BOOT_REASONS.items():
            with self.subTest(code=code), self.assertRaises(worker.BootFailure) as fail:
                self.launch(b"arbitrary info\nZiVoiceBlocked "+code.encode()+b"\n", alive=False)
            self.assertEqual(worker.error_message(fail.exception), reason)
        with self.assertRaisesRegex(worker.BootFailure, "未提供原因") as fail:
            self.launch(b"ZiVoiceBlocked sensitive content\n", alive=False)
        self.assertNotIn("sensitive", str(fail.exception))
        with self.assertRaisesRegex(worker.BootFailure, "初始化"):
            self.launch(b"ZiVoice startup failed\n", alive=False)

    def test_problem_launching_or_presenting(self):
        with patch.object(worker, "run", side_effect=OSError()) as run:
            with self.assertRaisesRegex(worker.BootFailure, "macOS"):
                worker.boot(self.app, self.root)
            worker.show_switch_failure("原因", "结果")
            self.assertNotIn("原因", run.call_args.args[2])
            self.assertEqual(run.call_args.args[-1], "原因\n\n结果")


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

    def test_specific_failure_after_verified_recovery(self):
        self.boot.side_effect = [worker.BootFailure("原账户未恢复"), None]
        with self.assertRaises(worker.BootFailure) as error:
            self.update()
        self.assertIn(OLD[1], error.exception.outcome)
        self.assertEqual(str(error.exception), "原账户未恢复")
        self.boot.assert_called_with(self.app, self.root, True)
        self.assertEqual(self.app.read_text(), OLD[0])

    def test_recovery_not_ready(self):
        self.boot.side_effect = [worker.BootFailure("快捷键不可用"), worker.BootFailure("初始化失败")]
        with self.assertRaises(worker.BootFailure) as error:
            self.update()
        self.assertIn("未确认启动", error.exception.outcome)
        self.assertEqual(str(error.exception), "快捷键不可用")
        self.assertEqual(self.app.read_text(), OLD[0])

    def test_active_failure_never_claims_recovery(self):
        self.running.side_effect = [False, True]
        self.boot.side_effect = worker.BootFailure("麦克风不可用")
        with self.assertRaises(worker.BootFailure) as error:
            self.update()
        self.assertIn("未自动回退", error.exception.outcome)
        self.assertEqual(self.app.read_text(), NEW[0])
        self.assertEqual(self.previous.read_text(), OLD[0])

    def test_version_changed(self):
        self.new.write_text(OLD[0])
        with self.assertRaises(ValueError):
            self.update()
        self.exchange.assert_not_called()


if __name__ == "__main__":
    unittest.main()
