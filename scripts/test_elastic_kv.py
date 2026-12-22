"""Headless, authenticated loopback test. Takes a server path and a local B3 GGUF.
Only generated tokens are used. No mic, GUI, daily profile or downloads.
"""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import time


def request(port, key, body=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=90)
    try:
        headers = {"Authorization": "Bearer " + key, "Content-Type": "application/json"}
        if body is None:
            conn.request("GET", "/v1/models", headers=headers)
        else:
            conn.request("POST", "/completion", json.dumps(body), headers)
        response = conn.getresponse()
        return response.status, json.loads(response.read())
    finally:
        conn.close()


def replay(server, model, policy):
    key = secrets.token_hex(36)
    capacity = {"A": 8192, "B": 4096, "C": 2048, "D": 8192}[policy]
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    args = [str(server), "--model", str(model), "--ctx-size", str(capacity),
            "--parallel", "1", "--gpu-layers", "all", "--host", "127.0.0.1", "--port", str(port),
            "--no-webui", "--no-slots", "--threads", "4", "--poll", "0", "--poll-batch", "0"]
    env = {"LLAMA_API_KEY": key, "PATH": "/usr/bin:/bin", "HOME": str(Path.home()),
           "TMPDIR": os.getenv("TMPDIR", "/tmp")}
    if policy == "D":
        args.extend(["--cache-ram", "0"])
        env["ZIVOICE_ELASTIC_KV"] = "1"
    child = subprocess.Popen(args, env=env, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        end = time.monotonic() + 60
        while time.monotonic() < end and child.poll() is None:
            try:
                if request(port, key)[0] == 200:
                    break
            except OSError:
                pass
            time.sleep(.15)
        else:
            raise RuntimeError("Isolated server startup failed")
        results = []
        # Cross the short allocation during generation, then during prefill.
        # Return to a short prompt after each attempt, including rejection.
        for n in (64, 2045, 65, 4100, 66, 8193, 64):
            data = {"prompt": [100 + (j * 7 + n) % 313 for j in range(n)],
                    "n_predict": 12, "temperature": 0, "ignore_eos": True,
                    "cache_prompt": True, "return_tokens": True}
            code, res = request(port, key, data)
            if n >= capacity:
                if code not in (400, 413):
                    raise RuntimeError(f"oversized prompt {n} returned {code}")
                results.append([n, code])
            else:
                tokens = res.get("tokens", [])
                if code != 200 or res.get("tokens_evaluated") != n:
                    raise RuntimeError(f"invalid prompt accounting for {n} ({code})")
                if n + 12 < capacity and (res.get("truncated") or len(tokens) != 12):
                    raise RuntimeError(f"incomplete in-range generation for {n}")
                digest = hashlib.sha256(json.dumps(tokens).encode()).hexdigest()
                results.append([n, code, len(tokens), res.get("truncated"), digest])
        if child.poll() is not None or results[0] != results[-1]:
            raise RuntimeError("short request after growth or rejection changed")
        return results
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=8)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("server", type=Path)
    parser.add_argument("model", type=Path)
    parser.add_argument("policy", choices=list("ABCD"))
    args = parser.parse_args()
    print(json.dumps(replay(args.server.resolve(strict=True), args.model.resolve(strict=True), args.policy)))
