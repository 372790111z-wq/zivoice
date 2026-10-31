"""Adversarial installer checks on disposable fixtures; no live app or downloads."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import urllib.error

import install_support as s
import setup_mac
import build_mac


class Response(io.BytesIO):
    def __init__(self, body, status=200, headers=None):
        super().__init__(body)
        self.status = status
        self.headers = headers or {}


class InstallerChecks(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ZiVoice install fixture ")
        self.root = Path(self.temp.name)
        self.body = b"public-fixture"
        self.entry = {"path": "fixture.bin", "bytes": len(self.body), "sha256": hashlib.sha256(self.body).hexdigest(),
                      "url": "https://huggingface.co/owner/model/resolve/" + "a" * 40 + "/fixture.bin"}

    def tearDown(self):
        self.temp.cleanup()

    def test_pinned_real_contracts(self):
        self.assertEqual(len(s.model_manifest(setup_mac.REPO)["assets"]), 11)
        self.assertEqual(len(s.requirements(setup_mac.REPO / "install/asr-requirements.lock")), 39)

    def test_traversal_paths_rejected(self):
        for name in ("../out", "/out", "a/../out", "a//out", "./out", "a\n/out", "a\\out"):
            with self.subTest(name=name), self.assertRaises(s.InstallError):
                s.managed(self.root, name)

    def test_managed_symlink_rejected(self):
        (self.root / "link").symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(s.InstallError):
            s.managed(self.root, "link/file")

    def test_bad_asset_contracts_rejected(self):
        for change in ({"sha256": "bad"}, {"bytes": True}, {"bytes": 0}, {"url": "http://huggingface.co/x"},
                       {"url": "https://user:secret@huggingface.co/x"}, {"url": "https://other.example/x"}):
            with self.subTest(change=change), self.assertRaises(s.InstallError):
                s.validate_entry(dict(self.entry, **change))

    def test_download_complete_and_idempotent(self):
        p = self.root / "fixture.bin"
        self.assertEqual(s.download(self.entry, p, lambda req: Response(self.body)), "downloaded")
        before = p.stat().st_mtime_ns
        self.assertEqual(s.download(self.entry, p, lambda req: self.fail("network called for valid file")), "reused")
        self.assertEqual(before, p.stat().st_mtime_ns)

    def test_corrupt_existing_not_overwritten(self):
        p = self.root / "fixture.bin"; p.write_bytes(b"user existing data")
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p, lambda req: self.fail("network before conflict detection"))
        self.assertEqual(p.read_bytes(), b"user existing data")

    def test_download_symlink_not_followed(self):
        p = self.root / "fixture.bin"; other = self.root / "outside"; other.write_bytes(b"preserve")
        p.symlink_to(other)
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p)
        self.assertEqual(other.read_bytes(), b"preserve")

    def part(self, p):
        return p.with_name("." + p.name + "." + self.entry["sha256"][:12] + ".partial")

    def test_partial_resume_exact_range(self):
        p = self.root / "fixture.bin"; self.part(p).write_bytes(self.body[:3])
        def response(req):
            self.assertEqual(req.get_header("Range"), "bytes=3-13")
            return Response(self.body[3:], 206, {"Content-Range": "bytes 3-13/14"})
        s.download(self.entry, p, response)
        self.assertEqual(p.read_bytes(), self.body)

    def test_large_asset_download_uses_bounded_ranges(self):
        p = self.root / "fixture.bin"; requested = []
        def response(req):
            header = req.get_header("Range"); requested.append(header)
            begin, end = [int(x) for x in header.split("=")[1].split("-")]
            return Response(self.body[begin:end+1], 206, {"Content-Range": "bytes " + str(begin) + "-" + str(end) + "/14"})
        with patch.object(s, "DOWNLOAD_RANGE_BYTES", 4):
            s.download(self.entry, p, response)
        self.assertEqual(requested, ["bytes=0-3", "bytes=4-7", "bytes=8-11", "bytes=12-13"])
        self.assertEqual(p.read_bytes(), self.body)

    def test_progress_reports_resumed_real_byte_offsets(self):
        p = self.root / "fixture.bin"; self.part(p).write_bytes(self.body[:3]); progress=[]
        s.download(self.entry,p,lambda req:Response(self.body[3:],206,{"Content-Range":"bytes 3-13/14"}),lambda offset,total:progress.append((offset,total)))
        self.assertEqual(progress[-1],(14,14)); self.assertEqual(p.read_bytes(),self.body)

    def test_pause_callback_preserves_partial_without_publishing(self):
        p = self.root / "fixture.bin"
        def pause(offset,total):raise InterruptedError("fixture pause")
        with self.assertRaises(InterruptedError):s.download(self.entry,p,lambda req:Response(self.body),pause)
        self.assertFalse(p.exists()); self.assertEqual(self.part(p).read_bytes(),self.body)
        s.download(self.entry,p,lambda req:Response(self.body))
        self.assertEqual(p.read_bytes(),self.body)

    def test_unavailable_public_route_tries_alternate_https_route(self):
        class Opener:
            def __init__(self, fail): self.fail = fail
            def open(self, request, timeout):
                if self.fail: raise s.urllib.error.URLError("fixture unavailable")
                return Response(b"verified separately by pinned hash")
        with patch.object(s.urllib.request, "build_opener", side_effect=[Opener(True), Opener(False)]) as build:
            response = s.open_https(s.urllib.request.Request(self.entry["url"]))
            self.assertEqual(response.status, 200)
            self.assertEqual(build.call_count, 2)

    def test_ignored_range_restarts_only_partial(self):
        p = self.root / "fixture.bin"; self.part(p).write_bytes(self.body[:3])
        s.download(self.entry, p, lambda req: Response(self.body))
        self.assertEqual(p.read_bytes(), self.body)

    def test_inconsistent_range_never_installs(self):
        p = self.root / "fixture.bin"; self.part(p).write_bytes(self.body[:3])
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p, lambda req: Response(self.body[3:], 206, {"Content-Range": "bytes 0-13/14"}))
        self.assertFalse(p.exists())
        self.assertEqual(self.part(p).read_bytes(), self.body[:3])

    def test_resume_hardlink_rejected(self):
        p = self.root / "fixture.bin"; other = self.root / "other"; other.write_bytes(b"saved")
        os.link(other, self.part(p))
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p)
        self.assertEqual(other.read_bytes(), b"saved")

    def test_partial_interruption_preserved(self):
        p = self.root / "fixture.bin"
        class Interrupted(Response):
            first = True
            def read(self, count=-1):
                if self.first:
                    self.first = False; return b"pub"
                raise urllib.error.URLError("fixture disconnect")
        with self.assertRaises(urllib.error.URLError):
            s.download(self.entry, p, lambda req: Interrupted(b""))
        self.assertFalse(p.exists())
        self.assertEqual(self.part(p).read_bytes(), b"pub")

    def test_bad_hash_quarantined_without_final(self):
        p = self.root / "fixture.bin"
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p, lambda req: Response(b"x" * len(self.body)))
        self.assertFalse(p.exists())
        self.assertEqual(len([p for p in self.root.iterdir() if ".invalid-" in p.name]), 1)

    def test_oversize_cannot_be_published(self):
        p = self.root / "fixture.bin"
        with self.assertRaises(s.InstallError):
            s.download(self.entry, p, lambda req: Response(self.body + b"extra"))
        self.assertFalse(p.exists())

    def test_import_rejects_concurrent_destination(self):
        source = self.root / "source"; source.write_bytes(self.body)
        p = self.root / "fixture.bin"; p.write_bytes(b"concurrent user data")
        with self.assertRaises(FileExistsError):
            s.atomic_copy(source, p, self.entry)
        self.assertEqual(p.read_bytes(), b"concurrent user data")
        self.assertEqual(source.read_bytes(), self.body)

    def test_install_mutex(self):
        with s.install_lock(self.root):
            with self.assertRaises(s.InstallError):
                with s.install_lock(self.root):
                    self.fail("second installer entered")

    def test_existing_unknown_venv_preserved(self):
        venv = self.root / "venv"; venv.mkdir(); (venv / "private").write_text("keep")
        lock = self.root / "lock"; lock.write_text("fixture==1 --hash=sha256:" + self.entry["sha256"] + "\n")
        with patch.object(s, "runtime_valid", return_value=False), patch.object(s, "run", side_effect=AssertionError("must not execute")):
            with self.assertRaises(s.InstallError):
                s.install_venv("unused", venv, lock, self.root / "cache")
        self.assertEqual((venv / "private").read_text(), "keep")

    def test_valid_cached_wheel_needs_no_index(self):
        cache = self.root / "wheels"; cache.mkdir(); (cache / "fixture-1-py3-none-any.whl").write_bytes(self.body)
        lock = self.root / "lock"; lock.write_text("fixture==1 --hash=sha256:" + self.entry["sha256"] + "\n")
        with patch.object(s, "open_https", side_effect=AssertionError("no network")):
            self.assertEqual(s.prepare_wheels(lock, cache), ["fixture-1-py3-none-any.whl"])

    def test_index_cannot_replace_locked_wheel(self):
        lock = self.root / "lock"; lock.write_text("fixture==1 --hash=sha256:" + self.entry["sha256"] + "\n")
        with patch.object(s, "open_https", return_value=Response(json.dumps({"urls": []}).encode())):
            with self.assertRaises(s.InstallError):
                s.prepare_wheels(lock, self.root / "cache")

    def test_unexpected_model_code_rejected(self):
        path = self.root / "Models/Qwen3-ASR-0.6B-8bit"; path.mkdir(parents=True)
        (path / "custom.py").write_text("raise AssertionError('must not run')")
        with self.assertRaises(s.InstallError):
            s.model_status(setup_mac.REPO, self.root)

    def test_native_lock_sources_pinned(self):
        value = setup_mac.native_lock(setup_mac.REPO)
        self.assertEqual(set(value["sources"]), {"whisper", "llama"})
        self.assertEqual(value["sources"]["whisper"]["revision"], "f049fff95a089aa9969deb009cdd4892b3e74916")

    def archive(self, members):
        p = self.root / "source.tar.gz"
        with tarfile.open(p, "w:gz") as tar:
            for name, kind in members:
                m = tarfile.TarInfo(name); m.type = kind
                if kind == tarfile.REGTYPE:
                    m.size = 4; tar.addfile(m, io.BytesIO(b"data"))
                else:
                    m.linkname = "../../escape"; tar.addfile(m)
        return p

    def test_archive_regular_files_with_spaces(self):
        p = self.archive([("fixed-root/a file.txt", tarfile.REGTYPE)])
        s.safe_extract(p, self.root / "sources")
        self.assertEqual((self.root / "sources/a file.txt").read_bytes(), b"data")

    def test_archive_traversal_and_links_rejected_before_writes(self):
        for name, kind in [("root/../../escape", tarfile.REGTYPE), ("/escape", tarfile.REGTYPE),
                           ("root/link", tarfile.SYMTYPE), ("root/link", tarfile.LNKTYPE), ("root/fifo", tarfile.FIFOTYPE)]:
            with self.subTest(name=name, kind=kind):
                p = self.archive([(name, kind)])
                with self.assertRaises(s.InstallError):
                    s.safe_extract(p, self.root / "sources")
                self.assertFalse((self.root / "sources").exists())

    def test_archive_multiple_roots_rejected(self):
        p = self.archive([("one/a", tarfile.REGTYPE), ("two/b", tarfile.REGTYPE)])
        with self.assertRaises(s.InstallError):
            s.safe_extract(p, self.root / "sources")

    def test_readonly_check_does_not_create_data_root(self):
        data = self.root / "not created"
        with patch.object(setup_mac, "platform_check", return_value={}), \
             patch.object(setup_mac, "find_python", side_effect=s.InstallError("missing")), \
             patch.object(setup_mac, "native_valid", return_value=False):
            result = setup_mac.status(setup_mac.REPO, data)
        self.assertFalse(result["readyForBuild"])
        self.assertFalse(data.exists())

    def test_no_signing_fallback(self):
        for identity in (None, "", "-"):
            with self.subTest(identity=identity), self.assertRaises(s.InstallError):
                build_mac.signing_identity(identity)

    def test_running_app_is_not_replaced(self):
        output = self.root / "ZiVoice.app"; output.mkdir(); (output / "marker").write_text("keep")
        args = argparse.Namespace(output=output, data_dir=self.root, signing_identity="unused", check=False)
        with patch.object(build_mac, "platform_check"), patch.object(build_mac, "running_app", return_value=True), \
             patch.object(build_mac, "signing_identity", side_effect=AssertionError("must stop before signer")):
            with self.assertRaises(s.InstallError):
                build_mac.build(args)
        self.assertEqual((output / "marker").read_text(), "keep")

    def test_output_alias_resolved_before_running_check(self):
        real = self.root / "real"; real.mkdir()
        alias = self.root / "alias"; alias.symlink_to(real, target_is_directory=True)
        output = alias / "ZiVoice.app"
        args = argparse.Namespace(output=output, data_dir=self.root, signing_identity="unused", check=False)
        def running(path):
            self.assertEqual(path, (real / "ZiVoice.app").resolve())
            return True
        with patch.object(build_mac, "platform_check"), patch.object(build_mac, "running_app", side_effect=running):
            with self.assertRaises(s.InstallError):
                build_mac.build(args)
        self.assertFalse((real / "ZiVoice.app").exists())

    def test_unknown_app_directory_preserved(self):
        output = self.root / "Unrelated.app"; output.mkdir(); (output / "private").write_text("keep")
        args = argparse.Namespace(output=output, data_dir=self.root, signing_identity="unused", check=False)
        with patch.object(build_mac, "platform_check"), patch.object(build_mac, "running_app", return_value=False), \
             patch.object(build_mac, "signing_identity", side_effect=AssertionError("must not reach signer")):
            with self.assertRaises(s.InstallError): build_mac.build(args)
        self.assertEqual((output / "private").read_text(), "keep")

    def test_nested_app_output_rejected(self):
        args = argparse.Namespace(output=self.root / "Existing.app/Contents/New.app", data_dir=self.root,
                                  signing_identity="unused", check=False)
        with patch.object(build_mac, "platform_check"), patch.object(build_mac, "running_app", side_effect=AssertionError("must stop before process lookup")):
            with self.assertRaises(s.InstallError): build_mac.build(args)
        self.assertFalse((self.root / "Existing.app").exists())

    def test_https_redirect_cannot_downgrade_or_add_credentials(self):
        request = s.urllib.request.Request(self.entry["url"])
        for url in ("http://huggingface.co/file", "https://user:password@huggingface.co/file"):
            with self.subTest(url=url), self.assertRaises(s.InstallError):
                s.HTTPSRedirect().redirect_request(request, None, 302, "fixture", {}, url)

    def test_modified_native_cache_rejected_without_rebuilding(self):
        repo = setup_mac.REPO
        directory = s.native_directory(repo, self.root)
        (directory / "bin").mkdir(parents=True)
        entries = {}
        for name in ("llama-server", "whisper-cli", "zivoice-asr-worker"):
            p = directory / "bin" / name; p.write_bytes(self.body); p.chmod(0o700)
            entries[name] = {"bytes": len(self.body), "sha256": self.entry["sha256"]}
        (directory / "manifest.json").write_text(json.dumps({"contract": s.native_contract(repo), "binaries": entries}))
        with patch.object(s, "audit_binary", return_value=[]):
            self.assertTrue(s.native_valid(repo, self.root))
            p = directory / "bin/llama-server"; p.write_bytes(b"modified")
            self.assertFalse(s.native_valid(repo, self.root))
            with patch.object(setup_mac, "run", side_effect=AssertionError("must not rebuild over unknown data")):
                with self.assertRaises(s.InstallError):
                    setup_mac.install_native(repo, self.root, "unused")
            self.assertEqual(p.read_bytes(), b"modified")


if __name__ == "__main__":
    unittest.main(verbosity=2)
