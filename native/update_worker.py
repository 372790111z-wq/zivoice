"""Private release helper. No application database, credentials or audio access."""
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import urllib.error

REPO = "372790111z-wq/zivoice"
FEED = "https://github.com/" + REPO + "/releases/latest/download/ZiVoice-update.json"
API = "https://api.github.com/repos/" + REPO + "/releases/latest"
REQUIREMENT = ('identifier "com.zivoice.desktop" and certificate leaf = '
               'H"6437c90076e00bd5144804de778aa39afcd8fd24"')
NAME = "ZiVoice.app"
BUILD = r"[0-9]{12}"
VERSION = r"[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}"
MAX_BYTES = 1024 ** 3


def require(condition, message="未通过版本或签名检查"):
    if not condition:
        raise ValueError(message)


def parse_release(data):
    require(data["draft"] is False and data["prerelease"] is False)
    tag = data["tag_name"]
    require(re.fullmatch("zivoice-daily-" + BUILD, tag))
    build = tag[-12:]
    matches = []
    for asset in data["assets"]:
        m = re.fullmatch(r"ZiVoice-(" + VERSION + ")-" + build + r"-arm64\.dmg", asset["name"])
        if m:
            matches.append((asset, m[1]))
    require(len(matches) == 1)
    asset, version = matches[0]
    url = f"https://github.com/{REPO}/releases/download/{tag}/{asset['name']}"
    require(asset["state"] == "uploaded" and asset["browser_download_url"] == url)
    require(type(asset["size"]) is int and 0 < asset["size"] <= MAX_BYTES)
    require(re.fullmatch(r"sha256:[a-f0-9]{64}", asset["digest"]))
    return dict(version=version, build=build, notes=(data.get("body") or "")[:2000],
                digest=asset["digest"][7:], url=url, size=asset["size"])


class Redirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        dest = urllib.parse.urlsplit(newurl)
        require(dest.scheme == "https" and dest.netloc in
                ("github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"))
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url):
    import truststore
    truststore.inject_into_ssl()
    request = urllib.request.Request(url, headers={"User-Agent": "ZiVoice-Updater", "Cache-Control": "no-cache"})
    return urllib.request.build_opener(Redirect()).open(request, timeout=24)


def latest():
    # Stable Release attachment works without a token or the shared REST quota.
    # Older releases may not have the attachment. Never retry malformed metadata.
    try:
        stream = fetch(FEED)
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
        stream = fetch(API)
    with stream as response:
        data = response.read(1024 * 1024 + 1)
        require(len(data) <= 1024 * 1024)
        return parse_release(json.loads(data))


def download(response, release, path):
    digest = hashlib.sha256()
    size = 0
    deadline = time.monotonic() + 1200
    with path.open("xb") as out:
        while True:
            block = response.read(1024 * 512)
            if not block:
                break
            size += len(block)
            require(size <= release["size"] and time.monotonic() < deadline)
            digest.update(block)
            out.write(block)
    require(size == release["size"] and digest.hexdigest() == release["digest"])


def run(*args, timeout=120):
    return subprocess.check_output(args, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=timeout)


def identity(app):
    require(app.is_dir() and app.resolve() == app)
    run("/usr/bin/codesign", "--verify", "--strict", "--deep", "-R=" + REQUIREMENT, app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "com.zivoice.desktop" and info["CFBundleExecutable"] == "ZiVoice")
    build, version = info["CFBundleVersion"], info["CFBundleShortVersionString"]
    require(re.fullmatch(BUILD, build) and re.fullmatch(VERSION, version))
    return build, version


def stage(release, root):
    image, mount, candidate = root / "download.dmg", root / "volume", root / NAME
    with fetch(release["url"]) as response:
        download(response, release, image)
    mount.mkdir()
    run("/usr/bin/hdiutil", "attach", image, "-readonly", "-nobrowse", "-noautoopen",
        "-mountpoint", mount, "-quiet")
    try:
        require(os.path.ismount(mount) and (mount / NAME).resolve() == mount / NAME)
        run("/usr/bin/ditto", mount / NAME, candidate)
    finally:
        run("/usr/bin/hdiutil", "detach", mount, "-quiet")
    require(identity(candidate) == (release["build"], release["version"]))
    run(candidate / "Contents/MacOS/ZiVoice", "--self-use-runtime-check")
    return candidate


def exchange(left, right):
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if rename(os.fsencode(left), os.fsencode(right), 2) != 0:
        raise OSError(ctypes.get_errno(), "应用交换失败")


def running(app):
    exe = str(app / "Contents/MacOS/ZiVoice")
    return exe in run("/bin/ps", "-axo", "comm=").decode(errors="replace").splitlines()


def boot(app, root):
    log = root / ("boot-" + str(time.time_ns()))
    log.touch(mode=0o600, exist_ok=False)
    run("/usr/bin/open", "-g", "-n", "--stderr", log, app, "--args", "--quiet-upgrade")
    for i in range(120):
        time.sleep(0.5)
        if running(app):
            if b"ZiVoiceReady input=true music=true daily=true" in log.read_bytes().splitlines():
                return
        elif i >= 10:
            break
    raise RuntimeError("未收到启动确认")


def activate(app, candidate, root, previous, expected, requested):
    # Never remove the only copy of either version. A live app always takes priority.
    changed = False
    installing = candidate != previous
    earlier = root / "Earlier.app"
    saved, staged = False, False
    try:
        require(identity(app) == expected and identity(candidate) == requested)
        require(not running(app))
        if installing:
            if previous.exists():
                previous.rename(earlier)
                saved = True
            candidate.rename(previous)
            staged = True
        exchange(app, previous)
        changed = True
        require(identity(app) == requested)
        boot(app, root)
    except Exception:
        # If a person is using the new application, leave it running with a
        # valid manual rollback. Never exchange files under a live process.
        if changed and running(app):
            raise
        if changed:
            require(identity(previous) == expected)
            exchange(app, previous)
        if staged:
            previous.rename(candidate)
        if saved:
            earlier.rename(previous)
        if not running(app) and identity(app) == expected:
            boot(app, root)
        raise


def prepare(app, parent, action, target, digest):
    require(app in (Path.home() / "Applications" / NAME, Path("/Applications") / NAME),
            "请先把应用移入应用程序文件夹")
    require(os.access(app.parent, os.W_OK) and app.stat().st_uid == os.getuid(), "应用目录不可写")
    base = app.parent / ".ZiVoice-updates"
    base.mkdir(mode=0o700, exist_ok=True)
    require(base.resolve() == base and base.stat().st_uid == os.getuid() and not base.stat().st_mode & 0o077)
    lock = os.open(base / "lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    root = Path(tempfile.mkdtemp(dir=base))
    previous = base / "Previous.app"
    committed = False
    try:
        expected = identity(app)
        if action == "restore":
            candidate = previous
            requested = identity(candidate)
            require(requested[0] == target and target < expected[0])
        else:
            require(action == "install" and target > expected[0])
            release = latest()
            require(release["build"] == target and release["digest"] == digest)
            require(shutil.disk_usage(base).free > release["size"] + 1500 * 1024**2, "可用空间不足")
            candidate = stage(release, root)
            requested = target, release["version"]
        require(os.getppid() == parent)
        print('{"prepared":true}', flush=True)
        if sys.stdin.buffer.readline(16) != b"commit\n":
            return
        committed = True
        for _ in range(160):
            if os.getppid() != parent and not running(app):
                activate(app, candidate, root, previous, expected, requested)
                return
            time.sleep(0.125)
    finally:
        # Never traverse a live mounted volume or discard a post-swap backup.
        if not os.path.ismount(root / "volume"):
            if not committed:
                shutil.rmtree(root, ignore_errors=True)
            else:
                (root / "download.dmg").unlink(missing_ok=True)


def main():
    os.umask(0o077)
    app = Path(__file__).resolve().parents[2]
    action, pid, target, digest = sys.argv[1:]
    require(int(pid) == os.getppid() and int(pid) > 1)
    if action == "check":
        print(json.dumps(latest(), ensure_ascii=False))
    else:
        prepare(app, int(pid), action, target, digest)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        print('{"error":true}', flush=True)
        sys.exit(1)
