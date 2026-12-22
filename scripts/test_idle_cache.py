"""Headless protocol tests. No microphone, UI, socket or model required."""
import io
import json
import os
from pathlib import Path
import runpy
import struct
from types import SimpleNamespace
import unittest

import numpy as np

worker = runpy.run_path(str(Path(__file__).resolve().parents[1] / "native/qwen_asr_worker.py"))
header = worker["idle_header"]
process = worker["process_frame"]
request = struct.pack("!II", 4, 1)


class IdleTests(unittest.TestCase):
    def test_ready_and_eof_skip_cache_cleanup(self):
        calls = []
        r, w = os.pipe()
        with os.fdopen(r, "rb", buffering=0) as stream:
            with os.fdopen(w, "wb", buffering=0) as out:
                out.write(request * 2)
                for _ in range(2):
                    self.assertEqual(header(stream, lambda: calls.append(1)), request)
            with self.assertRaises(EOFError):
                header(stream, lambda: calls.append(1))
        self.assertFalse(calls)

    def test_timeout_once_and_preserve_frame(self):
        calls = []
        def timeout(readable, writable, errors, duration):
            calls.append(duration)
            return [], [], []
        def trim():
            calls.append("trim")
            raise RuntimeError("unavailable")
        stream = io.BytesIO(request + b"tail")
        self.assertEqual(header(stream, trim, timeout), request)
        self.assertEqual(calls, [60.0, "trim"])
        self.assertEqual(stream.read(), b"tail")

    def test_partial_header_and_broken_wait(self):
        def interrupted(*args):
            raise OSError()
        with self.assertRaises(EOFError):
            header(io.BytesIO(request[:7]), self.fail, interrupted)
        self.assertEqual(header(io.BytesIO(request), self.fail, interrupted), request)

    def test_bounded_large_reads(self):
        class Reader(io.BytesIO):
            def read(self, count):
                if count > 65536:
                    raise ValueError("oversize read")
                return super().read(min(997, count))
        sample = bytes(range(256)) * 4096
        self.assertEqual(worker["exact"](Reader(sample), len(sample)), sample)

    def test_hint_framing_silence_and_invalid_audio(self):
        words = json.dumps(["ZiVoice"]).encode()
        for value, code, status in [(0, "no_speech", "no_speech"), (0, "error", "error"),
                                    (float("nan"), "speech", "error"), (2, "speech", "error")]:
            audio = struct.pack("<ffff", 0, value, 0, 0)
            stream = io.BytesIO(struct.pack("!I",len(words)) + words + audio + request)
            reply = json.dumps({"status":code}).encode()
            gate = SimpleNamespace(stdin=io.BytesIO(), stdout=io.BytesIO(struct.pack("!I",len(reply)) + reply))
            result = process(stream, 4, 13, None, gate, np, "test")
            self.assertEqual(result["status"],status)
            self.assertEqual(gate.stdin.getvalue(), request + audio if value == 0 else b"")
            self.assertEqual(stream.read(),request)


if __name__ == "__main__":
    unittest.main()
