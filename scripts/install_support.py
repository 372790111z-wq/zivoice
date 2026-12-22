"""Pinned installer primitives. No app state, Keychain, microphone or editor access."""
from __future__ import annotations

import ast
import contextlib
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


class InstallError(Exception):
    pass


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def relative(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9._/-]+", value):
        raise InstallError("Invalid relative asset path")
    p = PurePosixPath(value)
    if p.is_absolute() or any(x in ("", ".", "..") for x in value.split("/")):
        raise InstallError("Asset path escapes its managed directory")
    return p


def managed(root, name):
    p = Path(root)
    if p.is_symlink():
        raise InstallError("Managed directory is a symlink: " + str(p))
    p = p.resolve()
    for component in relative(name).parts:
        p = p / component
        if p.is_symlink():
            raise InstallError("Refusing managed symlink: " + str(p))
    return p


def valid_asset(path, entry):
    p = Path(path)
    return (not p.is_symlink() and p.is_file() and
            p.stat().st_size == entry["bytes"] and digest(p) == entry["sha256"])


def validate_entry(entry):
    relative(entry["path"])
    if type(entry.get("bytes")) is not int or not 0 < entry["bytes"] < 4 * 1024 ** 3:
        raise InstallError("Invalid pinned asset length")
    if not re.fullmatch(r"[a-f0-9]{64}", entry.get("sha256", "")):
        raise InstallError("Missing pinned SHA256")
    u = urllib.parse.urlsplit(entry.get("url", ""))
    if u.scheme != "https" or u.username or u.password or u.query or u.fragment:
        raise InstallError("Asset must use a credential-free pinned HTTPS URL")
    if u.hostname not in ("huggingface.co", "codeload.github.com", "files.pythonhosted.org"):
        raise InstallError("Unapproved artifact source")


def model_manifest(repo):
    value = json.loads((Path(repo) / "install/models.lock.json").read_text())
    if value.get("schema") != 1:
        raise InstallError("Unsupported model lock schema")
    paths = []
    for entry in value["assets"]:
        validate_entry(entry)
        if not re.search(r"/resolve/[a-f0-9]{40}/", entry["url"]):
            raise InstallError("Model source is not pinned to a commit")
        paths.append(entry["path"])
    if len(paths) != len(set(paths)):
        raise InstallError("Duplicate model destination")
    # The application's hard guards and the download manifest must agree.
    tree = ast.parse((Path(repo) / "native/qwen_asr_worker.py").read_text())
    hashes = next(ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign)
                  and any(isinstance(t, ast.Name) and t.id == "MODEL_HASHES" for t in n.targets))
    actual = {e["path"].split("/", 1)[1]: e["sha256"] for e in value["assets"]
              if e["path"].startswith("Qwen3-ASR-0.6B-8bit/")}
    if actual != hashes or len(value["assets"]) != len(hashes) + 2:
        raise InstallError("Model lock disagrees with the ASR worker contract")
    text = (Path(repo) / "native/LocalText.swift").read_text()
    vad = (Path(repo) / "native/Whisper.swift").read_text()
    for path, source in [("Qwen3-4B-Instruct-2507-Q4_K_M.gguf", text),
                         ("ggml-silero-v6.2.0.bin", vad)]:
        e = next(x for x in value["assets"] if x["path"] == path)
        if e["sha256"] not in source or str(e["bytes"]) not in source.replace("_", ""):
            raise InstallError("Model lock disagrees with native validation: " + path)
    asr = (Path(repo) / "native/QwenASR.swift").read_text()
    if "89e96d92ba34aca20b3e29fb10cc284097d1219f" not in asr:
        raise InstallError("ASR revision changed; review the install manifest")
    return value


def json_write(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    with open(temporary, "x", encoding="utf-8") as f:
        os.chmod(temporary, 0o600)
        json.dump(value, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(temporary, path)


@contextlib.contextmanager
def install_lock(data):
    path = managed(data, "Runtimes/install.lock")
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        if os.fstat(fd).st_nlink != 1 or os.fstat(fd).st_uid != os.getuid():
            raise InstallError("Unsafe installer lock file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise InstallError("Another ZiVoice installation is running; no changes made")
        yield
    finally:
        os.close(fd)


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        u = urllib.parse.urlsplit(newurl)
        if u.scheme != "https" or u.username or u.password:
            raise InstallError("Refusing insecure artifact redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def open_https(request):
    # Public immutable downloads only. HF commonly needs the user's configured
    # route, while large GitHub archives may fail on that route. Try both without
    # changing OS settings, disabling TLS verification, or sending account keys.
    host = urllib.parse.urlsplit(request.full_url).hostname or ""
    modes = ("system", "direct") if host == "huggingface.co" else ("direct", "system")
    for index, mode in enumerate(modes):
        handler = urllib.request.ProxyHandler() if mode == "system" else urllib.request.ProxyHandler({})
        try:
            return urllib.request.build_opener(handler, HTTPSRedirect()).open(request, timeout=20)
        except (urllib.error.URLError, TimeoutError, ConnectionResetError):
            if index == len(modes) - 1:
                raise


def atomic_copy(source, destination, entry):
    """Import an already verified model/cache asset; never replace existing data."""
    destination = Path(destination)
    if not valid_asset(source, entry):
        raise InstallError("Cached asset failed verification")
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    part = destination.with_name("." + destination.name + "." + uuid.uuid4().hex + ".import")
    try:
        with open(source, "rb") as incoming, open(part, "xb") as outgoing:
            os.chmod(part, 0o600)
            shutil.copyfileobj(incoming, outgoing, 4 * 1024 * 1024)
        if not valid_asset(part, entry):
            raise InstallError("Imported asset changed during copying")
        os.link(part, destination)  # exclusive commit, never overwrite a concurrent file
    finally:
        if part.exists():
            part.unlink()  # only this invocation's uniquely created temporary file


DOWNLOAD_RANGE_BYTES = 4 * 1024 * 1024


def download(entry, destination, opener=open_https, progress=None):
    validate_entry(entry)
    destination = Path(destination)
    if destination.is_symlink():
        raise InstallError("Refusing symlink destination")
    if destination.exists():
        if valid_asset(destination, entry):
            return "reused"
        raise InstallError("Existing file failed SHA256; preserved without replacement: " + str(destination))
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    part = destination.with_name("." + destination.name + "." + entry["sha256"][:12] + ".partial")
    if part.is_symlink():
        raise InstallError("Refusing partial-download symlink")
    offset = part.stat().st_size if part.exists() else 0
    if part.exists() and (not part.is_file() or part.stat().st_uid != os.getuid() or part.stat().st_nlink != 1):
        raise InstallError("Unsafe partial-download file")
    if offset > entry["bytes"]:
        raise InstallError("Oversized partial download preserved: " + str(part))
    last_progress = time.monotonic()
    while offset < entry["bytes"]:
        headers = {"User-Agent": "ZiVoice-fixed-installer/1"}
        end = min(entry["bytes"] - 1, offset + DOWNLOAD_RANGE_BYTES - 1)
        headers["Range"] = "bytes=" + str(offset) + "-" + str(end)
        with opener(urllib.request.Request(entry["url"], headers=headers)) as response:
            if response.status == 206:
                range_header = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", response.headers.get("Content-Range", ""))
                if (not range_header or int(range_header[1]) != offset or int(range_header[3]) != entry["bytes"]
                        or not offset <= int(range_header[2]) <= end):
                    raise InstallError("Server returned an inconsistent resume range")
                segment_size = int(range_header[2]) - offset + 1
            elif response.status == 200:
                offset = 0  # server ignored Range; restart only our partial file
                segment_size = entry["bytes"]
            else:
                raise InstallError("Unexpected artifact HTTP response: " + str(response.status))
            fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
            observed = os.fstat(fd)
            if not stat.S_ISREG(observed.st_mode) or observed.st_uid != os.getuid() or observed.st_nlink != 1:
                os.close(fd)
                raise InstallError("Unsafe opened partial-download file")
            if offset:
                if observed.st_size != offset:
                    os.close(fd); raise InstallError("Partial download changed concurrently")
                os.lseek(fd, offset, os.SEEK_SET)
            else:
                os.ftruncate(fd, 0)
            with os.fdopen(fd, "ab" if offset else "wb") as f:
                received = 0
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    received += len(chunk)
                    offset += len(chunk)
                    if offset > entry["bytes"] or received > segment_size:
                        raise InstallError("Artifact exceeds pinned length")
                    f.write(chunk)
                    if progress:
                        progress(offset, entry["bytes"])
                    elif time.monotonic() - last_progress >= 5:
                        print(destination.name + ": " + str(round(offset / 1048576, 1)) + " MiB", flush=True)
                        last_progress = time.monotonic()
                if received != segment_size:
                    raise urllib.error.URLError("Artifact response ended before its declared range completed")
    if not valid_asset(part, entry):
        if part.stat().st_size == entry["bytes"]:
            part.rename(part.with_name(part.name + ".invalid-" + uuid.uuid4().hex[:8]))
        raise InstallError("Incomplete or SHA256-mismatched download; final file was not installed")
    os.link(part, destination)
    part.unlink()
    return "downloaded"


def fetch_asset(entry, destination):
    for attempt in range(3):
        try:
            return download(entry, destination)
        except (urllib.error.URLError, TimeoutError, ConnectionResetError, http.client.IncompleteRead) as error:
            if attempt == 2:
                raise InstallError("Artifact transfer failed after3 attempts; verified files were preserved and partial transfer can resume: " + entry["path"]) from error
            print("Transfer interrupted; retrying pinned asset " + entry["path"], flush=True)
            time.sleep(attempt + 1)


def install_models(repo, data, cache=None):
    result = []
    for entry in model_manifest(repo)["assets"]:
        target = managed(data, "Models/" + entry["path"])
        if target.exists() or target.is_symlink():
            if not valid_asset(target, entry):
                raise InstallError("Existing model failed SHA256; preserved: " + str(target))
            status = "reused"
        elif cache and valid_asset(managed(cache, entry["path"]), entry):
            atomic_copy(managed(cache, entry["path"]), target, entry)
            status = "imported"
        else:
            print("Downloading pinned model: " + entry["path"], flush=True)
            status = fetch_asset(entry, target)
        result.append({"path": entry["path"], "status": status})
    return result


def model_status(repo, data):
    manifest = model_manifest(repo)
    directory = managed(data, "Models/Qwen3-ASR-0.6B-8bit")
    allowed = {e["path"].split("/", 1)[1] for e in manifest["assets"] if e["path"].startswith("Qwen3-ASR-0.6B-8bit/")} | {"README.md"}
    if directory.is_dir():
        for p in directory.iterdir():
            if p.is_file() and p.suffix in {".json", ".safetensors", ".npz", ".py", ".txt", ".model", ".jinja"} and p.name not in allowed:
                raise InstallError("Unexpected ASR configuration/code asset preserved; use the exact pinned model layout")
    return [{"path": e["path"], "valid": valid_asset(managed(data, "Models/" + e["path"]), e)}
            for e in manifest["assets"]]


def requirements(path):
    result = {}
    for line in Path(path).read_text().splitlines():
        m = re.fullmatch(r"([A-Za-z0-9_.-]+)(?:\[stt\])?==([A-Za-z0-9.+-]+) --hash=sha256:([a-f0-9]{64})", line)
        if not m or m[1] in result:
            raise InstallError("Dependency lock must contain unique pinned wheel versions and hashes")
        result[m[1]] = m[2]
    if not result:
        raise InstallError("Empty dependency lock")
    return result


def prepare_wheels(lock, cache):
    """Resolve only the exact locked hashes, then install offline from that cache.

    A package index cannot select a different build or pull extra dependencies.
    No package-account credentials or pip user configuration are used.
    """
    from concurrent.futures import ThreadPoolExecutor
    cache = Path(cache)
    cache.mkdir(parents=True, exist_ok=True, mode=0o700)
    expected = requirements(lock)
    hashes = {}
    for line in Path(lock).read_text().splitlines():
        hashes[line.split("==", 1)[0].split("[", 1)[0]] = line.rsplit(":", 1)[1]
    cached = {digest(p): p.name for p in cache.glob("*.whl") if not p.is_symlink() and p.is_file()}
    def prepare(row):
        name, version = row
        if hashes[name] in cached:
            return cached[hashes[name]]
        url = "https://pypi.org/pypi/" + urllib.parse.quote(name) + "/" + urllib.parse.quote(version) + "/json"
        with open_https(urllib.request.Request(url)) as response:
            payload = response.read(4 * 1024 * 1024 + 1)
        if len(payload) > 4 * 1024 * 1024:
            raise InstallError("Unexpectedly large package metadata")
        matches = [x for x in json.loads(payload)["urls"]
                   if x["digests"]["sha256"] == hashes[name] and x["filename"].endswith(".whl")]
        if len(matches) != 1:
            raise InstallError("No unique published wheel matches the locked hash: " + name)
        wheel = matches[0]
        entry = {"path": wheel["filename"], "bytes": wheel["size"], "sha256": hashes[name], "url": wheel["url"]}
        validate_entry(entry)
        print("Preparing locked wheel: " + name + "==" + version, flush=True)
        fetch_asset(entry, managed(cache, wheel["filename"]))
        return wheel["filename"]
    with ThreadPoolExecutor(max_workers=4) as pool:
        return list(pool.map(prepare, expected.items()))


def clean_env():
    return {"HOME": str(Path.home()), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": os.getenv("TMPDIR", "/tmp"),
            "PYTHONDONTWRITEBYTECODE": "1", "PIP_DISABLE_PIP_VERSION_CHECK": "1"}


def run(command, log=None, env=None):
    print("Running: " + " ".join(str(x) for x in command[:4]), flush=True)
    if log:
        with open(log, "ab") as f:
            subprocess.run([str(x) for x in command], check=True, stdout=f, stderr=subprocess.STDOUT, env=env or clean_env())
    else:
        subprocess.run([str(x) for x in command], check=True, env=env or clean_env())


def runtime_valid(python, lock):
    if not Path(python).is_file():
        return False
    expected = requirements(lock)
    code = ("import sys,platform,json,importlib.metadata as m; "
            "assert sys.version_info[:2]==(3,12) and platform.machine()=='arm64'; "
            "e=json.loads(sys.argv[1]); assert all(m.version(k)==v for k,v in e.items())")
    result = subprocess.run([str(python), "-I", "-B", "-c", code, json.dumps(expected)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=clean_env())
    if result.returncode:
        return False
    return subprocess.run([str(python), "-I", "-B", "-m", "pip", "--isolated", "check"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=clean_env()).returncode == 0


def install_venv(python, directory, lock, cache):
    directory = Path(directory)
    if directory.is_symlink():
        raise InstallError("Refusing virtual environment symlink")
    executable = directory / "bin/python"
    if runtime_valid(executable, lock):
        return executable
    marker = directory / ".zivoice-installing.json"
    lock_digest = digest(lock)
    if directory.exists():
        if marker.is_symlink() or not marker.is_file() or json.loads(marker.read_text()).get("lockSHA256") != lock_digest:
            raise InstallError("Existing unrecognized/incompatible runtime preserved; use a fresh data directory or back it up explicitly: " + str(directory))
    else:
        directory.mkdir(parents=True, mode=0o700)
        json_write(marker, {"lockSHA256": lock_digest, "scope": "Resumable new ZiVoice environment; no app data"})
    run([python, "-I", "-B", "-m", "venv", str(directory)])
    prepare_wheels(lock, cache)
    run([executable, "-I", "-B", "-m", "pip", "--isolated", "--disable-pip-version-check", "install",
         "--no-deps", "--only-binary=:all:", "--require-hashes", "--no-index", "--find-links", str(cache),
         "--cache-dir", str(cache), "-r", str(lock)])
    if not runtime_valid(executable, lock):
        raise InstallError("Pinned environment failed version/platform/pip-check validation")
    marker.unlink()
    return executable


def safe_extract(archive, destination):
    destination = Path(destination)
    if destination.exists():
        raise InstallError("Refusing to overwrite a source directory")
    with tarfile.open(archive, "r:gz") as tar:
        members = tar.getmembers()
        roots = set()
        size = 0
        for item in members:
            p = PurePosixPath(item.name)
            if p.is_absolute() or ".." in p.parts or not p.parts or not (item.isdir() or item.isfile()):
                raise InstallError("Unsafe path/link/special file in pinned source archive")
            roots.add(p.parts[0]); size += item.size
        if len(roots) != 1 or size > 1024 ** 3 or len(members) > 30000:
            raise InstallError("Unexpected source archive layout or size")
        destination.mkdir(parents=True, mode=0o700)
        for item in members:
            parts = PurePosixPath(item.name).parts[1:]
            if not parts:
                continue
            target = destination.joinpath(*parts)
            if item.isdir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(item) as incoming, open(target, "xb") as outgoing:
                    shutil.copyfileobj(incoming, outgoing)
                target.chmod(0o755 if item.mode & 0o111 else 0o644)


def native_contract(repo):
    repo = Path(repo)
    h = hashlib.sha256()
    for name in ("install/native.lock.json", "native/CMakeLists.txt", "native/WhisperWorker.cpp", "native/llama-elastic.patch"):
        h.update(name.encode()); h.update((repo / name).read_bytes())
    return h.hexdigest()


def native_directory(repo, data):
    return managed(data, "Runtimes/native/" + native_contract(repo)[:20])


def audit_binary(path):
    if subprocess.check_output(["/usr/bin/lipo", "-archs", str(path)], text=True).strip() != "arm64":
        raise InstallError("Native runtime must be portable arm64")
    lines = subprocess.check_output(["/usr/bin/otool", "-L", str(path)], text=True).splitlines()[1:]
    dependencies = [x.strip().split(" (", 1)[0] for x in lines if x.strip()]
    if any(not x.startswith(("/usr/lib/", "/System/Library/")) for x in dependencies):
        raise InstallError("Native binary has an external dynamic dependency: " + str(path))
    return dependencies


def native_valid(repo, data):
    directory = native_directory(repo, data)
    marker = directory / "manifest.json"
    if not marker.is_file() or marker.is_symlink():
        return False
    value = json.loads(marker.read_text())
    if value.get("contract") != native_contract(repo) or set(value.get("binaries", {})) != {"llama-server", "whisper-cli", "zivoice-asr-worker"}:
        return False
    for name, entry in value["binaries"].items():
        p = managed(directory, "bin/" + name)
        if not valid_asset(p, entry) or not os.access(p, os.X_OK):
            return False
        audit_binary(p)
    return True
