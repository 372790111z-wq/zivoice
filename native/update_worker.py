"""Private release helper. Convert the closed local profile only when rolling back across the SQLite boundary."""
import ctypes
import errno
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import plistlib
import re
import select
import shutil
import ssl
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
RETRY_DELAYS = (1, 2, 4, 8)
MAX_RETRIES = 32
DOWNLOAD_TIMEOUT = 3600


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


class KeepAliveConnection(http.client.HTTPSConnection):
    # urllib forcibly sets Connection: close inside do_open, after Request headers
    # are built. Change only the outgoing header, including on redirected GETs.
    # Each response still owns its own socket. There is no shared connection pool.
    def request(self, method, url, body=None, headers=None, *, encode_chunked=False):
        outgoing = {k: v for k, v in (headers or {}).items() if k.lower() != "connection"}
        outgoing["Connection"] = "keep-alive"
        return super().request(method, url, body, outgoing, encode_chunked=encode_chunked)


class KeepAliveHandler(urllib.request.HTTPSHandler):
    def https_open(self, req):
        return self.do_open(KeepAliveConnection, req, context=self._context)


def fetch(url, offset=0, *, compat=False):
    import truststore
    truststore.inject_into_ssl()
    request = urllib.request.Request(url, headers={"User-Agent": "ZiVoice-Updater", "Cache-Control": "no-cache"})
    if offset:
        request.add_header("Range", f"bytes={offset}-")
    handler = urllib.request.HTTPSHandler() if compat else KeepAliveHandler()
    return urllib.request.build_opener(Redirect(), handler).open(request, timeout=24)


def manifest(url):
    for compat in (False, True):
        try:
            with network_call(fetch, url, compat=compat) as response:
                data = network_call(response.read, 1024 * 1024 + 1)
                require(len(data) <= 1024 * 1024)
                if getattr(response, "length", None):
                    raise TransferInterrupted()
                return parse_release(json.loads(data))
        except (urllib.error.HTTPError, ValueError) as exc:
            log_failure("manifest", exc, compat)
            raise
        except TransferInterrupted as exc:
            log_failure("manifest", exc, compat)
            if compat:
                raise


def latest():
    # Only a missing feed may fall back to the API. Never retry invalid metadata.
    try:
        return manifest(FEED)
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
        exc.close()
        return manifest(API)


class TransferInterrupted(ConnectionError):
    """Retry only transport failures, never local writes, progress pipes or validation."""


def failure_reason(exc):
    if isinstance(exc, TransferInterrupted):
        if exc.__cause__ is None:
            return "响应提前结束"
        exc = exc.__cause__
    if isinstance(exc, urllib.error.HTTPError):
        return f"服务器返回 HTTP {exc.code}"
    reason = getattr(exc, "reason", exc)
    if isinstance(reason, ssl.SSLCertVerificationError):
        return "服务器证书验证失败"
    if isinstance(reason, TimeoutError):
        return "网络连接超时"
    if isinstance(reason, (ssl.SSLEOFError, http.client.IncompleteRead)):
        return "响应提前结束"
    if isinstance(exc, ValueError):
        if str(exc).startswith("安装包校验失败"):
            return "文件摘要不符"
        if str(exc).startswith("服务器返回的下载范围"):
            return "下载范围不符"
        return "更新内容校验失败"
    return "网络连接中断"


def log_failure(stage, exc, compat, saved=0):
    # System log only. Never log signed URLs, headers, file paths or exception text.
    try:
        import syslog
        mode = "close" if compat else "keep-alive"
        syslog.syslog(syslog.LOG_WARNING,
                      f"ZiVoice update {stage} {mode} bytes={saved} reason={failure_reason(exc)}")
    except (ImportError, OSError, ValueError, RuntimeError):
        pass


def network_call(operation, *args, **kwargs):
    try:
        return operation(*args, **kwargs)
    except urllib.error.HTTPError as exc:
        if exc.code not in (408, 500, 502, 503, 504):
            raise
        exc.close()
        raise TransferInterrupted() from exc
    except (urllib.error.URLError, ConnectionError, TimeoutError, http.client.IncompleteRead,
            ssl.SSLEOFError) as exc:
        reason = getattr(exc, "reason", exc)
        if isinstance(reason, ssl.SSLCertVerificationError):
            raise
        raise TransferInterrupted() from exc
    except OSError as exc:
        if exc.errno not in (errno.ENETDOWN, errno.ENETRESET, errno.ENETUNREACH, errno.EHOSTUNREACH):
            raise
        raise TransferInterrupted() from exc


def verify_download(path, release, report):
    total = release["size"]
    if report:
        report("verify", total, total, 0)
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(512 * 1024), b""):
            digest.update(chunk)
        require(source.tell() == total, "安装包大小不符，请重新下载")
    require(digest.hexdigest() == release["digest"], "安装包校验失败，请重新下载")


def download(response, release, path, offset=0, report=None, deadline=None):
    total = release["size"]
    size = offset
    started = last = time.monotonic()
    if deadline is None:
        deadline = started + DOWNLOAD_TIMEOUT
    if report:
        report("download", size, total, 0)
    with path.open("ab" if offset else "xb") as out:
        require(out.tell() == offset)
        while True:
            block = network_call(response.read, 64 * 1024)
            if not block:
                break
            size += len(block)
            now = time.monotonic()
            require(size <= total, "安装包大小不符，请重新下载")
            if now > deadline:
                raise TimeoutError()
            out.write(block)
            if report and (now - last >= 0.3 or size == total):
                report("download", size, total, int((size-offset) / max(0.1, now-started)))
                last = now
    if size != total:
        if report:
            raise TransferInterrupted("下载中断，请重试")
        raise ValueError("下载中断，请重试")
    # Hash the completed file once, including resumed bytes, not on every reconnect.
    verify_download(path, release, report)


def wait_for_retry(delay, report):
    # Closing the command pipe cancels backoff immediately, including in the background.
    if report is progress:
        if select.select([sys.stdin.buffer], [], [], delay)[0]:
            raise InterruptedError()
    else:
        time.sleep(delay)


def download_attempt(release, path, offset, report, deadline, compat):
    url, total = release["url"], release["size"]
    try:
        stream = network_call(fetch, url, offset, compat=compat)
    except urllib.error.HTTPError as exc:
        if exc.code != 416 or not offset:
            raise
        exc.close()
        # Keep the partial file if opening the replacement stream also fails.
        stream = network_call(fetch, url, compat=compat)
        offset = 0
    with stream as response:
        if response.status == 200:
            offset = 0
        else:
            expected = f"bytes {offset}-{total-1}/{total}"
            require(response.status == 206 and response.headers.get("Content-Range") == expected,
                    "服务器返回的下载范围不符，请重试")
        if not offset:
            path.unlink(missing_ok=True)
        download(response, release, path, offset, report, deadline)


def retrieve(release, image, report):
    path = image.parent.parent / ("download-" + release["digest"] + ".part")
    total = release["size"]
    deadline = time.monotonic() + DOWNLOAD_TIMEOUT
    stalled = retries = 0
    high_water = 0
    while True:
        require(not path.is_symlink())
        offset = 0
        if path.exists():
            require(path.is_file() and path.stat().st_nlink == 1)
            offset = path.stat().st_size
            if offset > total or not offset:
                path.unlink()
                offset = 0
        high_water = max(high_water, offset)
        # Alternate only after transport failures. Reopen the canonical URL and
        # resume from bytes actually written, under the same deadline and budget.
        compat = retries % 2 == 1
        try:
            if offset == total:
                report("download", total, total, 0)
                verify_download(path, release, report)
            else:
                download_attempt(release, path, offset, report, deadline, compat)
            path.rename(image)
            return
        except urllib.error.HTTPError as exc:
            log_failure("download", exc, compat, offset)
            raise
        except ValueError as exc:
            log_failure("validation", exc, compat, offset)
            path.unlink(missing_ok=True)
            raise
        except TransferInterrupted as exc:
            saved = path.stat().st_size if path.exists() else 0
            log_failure("download", exc, compat, saved)
            if saved == total:
                continue
            stalled = 0 if saved > high_water else stalled + 1
            if stalled > len(RETRY_DELAYS) or retries >= MAX_RETRIES:
                raise
            delay = RETRY_DELAYS[max(0, stalled-1)]
            if time.monotonic() + delay >= deadline:
                raise
            retries += 1
            report("retry", saved, total, 0)
            wait_for_retry(delay, report)


def progress(phase, size, total, speed):
    # EOF on the command pipe cancels the operation. Never trust a UI percentage
    # as proof of readiness. The final acknowledgement follows all validation.
    if select.select([sys.stdin.buffer], [], [], 0)[0]:
        raise InterruptedError()
    print(json.dumps(dict(phase=phase, received=size, total=total, speed=speed)), flush=True)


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


def stage(release, root, report=None):
    image, mount, candidate = root / "download.dmg", root / "volume", root / NAME
    if report:
        retrieve(release, image, report)
        report("stage", release["size"], release["size"], 0)
    else:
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


# Only these codes may cross the stderr boundary into a visible message.
# Never include raw framework errors, account details or arbitrary process output.
BOOT_REASONS = {
    "declined": "已取消恢复登录。",
    "expired": "等待钥匙串确认超时，请在能操作这台 Mac 时重试。",
    "permission": "钥匙串未能恢复登录。重试时请在系统提示中选择「允许」。",
    "account": "原账户未恢复，请在设置中检查登录。",
    "shortcuts": "全局快捷键监听尚未启动，请稍后重试。",
    "setup": "请在 ZiVoice 主页完成首次准备。",
    "microphonePermission": "请在系统设置中允许 ZiVoice 使用麦克风。",
    "accessibility": "请在系统设置中允许 ZiVoice 使用辅助功能。",
    "inputMonitoring": "请在系统设置中允许 ZiVoice 使用输入监控。",
    "fn": "Fn 键监听未就绪，请检查 Fn 键设置。",
    "models": "本地模型未就绪，请在设置中完成准备。",
    "input": "所选麦克风不可用，请检查连接或改用自动检测。",
    "music": "录音时的播放保护未就绪。",
    "edition": "应用版本不匹配，请使用正式版安装包。",
    "startup": "无法初始化应用或打开本机资料，请检查磁盘空间和访问权限。",
}


class BootFailure(RuntimeError):
    pass


def boot(app, root, recovering=False):
    log = root / ("boot-" + str(time.time_ns()))
    log.touch(mode=0o600, exist_ok=False)
    mode = "recover" if recovering else "switch"
    try:
        run("/usr/bin/open", "-g", "-n", "--env", "ZIVOICE_UPDATE_HANDOFF=" + mode,
            "--stderr", log, app, "--args", "--quiet-upgrade")
    except (OSError, subprocess.SubprocessError) as exc:
        raise BootFailure("macOS 未能启动应用。") from exc
    limit = 120
    for i in range(370):
        time.sleep(0.5)
        live = running(app)
        lines = log.read_bytes().splitlines()
        if live and b"ZiVoiceReady input=true music=true daily=true" in lines:
            return
        if not recovering and b"ZiVoiceWaiting loginPermission" in lines:
            limit = 370
        if (not live and i >= 10) or i + 1 >= limit:
            break
    for code, message in BOOT_REASONS.items():
        if ("ZiVoiceBlocked " + code).encode() in lines:
            raise BootFailure(message)
    if b"ZiVoice startup failed" in lines:  # older target
        raise BootFailure(BOOT_REASONS["startup"])
    raise BootFailure("应用启动超时，未收到就绪确认。" if live else "应用在就绪前退出，未提供原因。")


def show_switch_failure(reason, outcome):
    # The old app has exited and its progress pipe no longer has a reader.
    # Use a standalone system dialog. Neither argv nor errors become script code.
    script = ('on run argv\n'
              'display alert "ZiVoice 未能完成版本切换" message (item 1 of argv) '
              'buttons {"知道了"} default button 1 giving up after 30\nend run')
    try:
        run("/usr/bin/osascript", "-e", script, reason + "\n\n" + outcome, timeout=35)
    except (OSError, subprocess.SubprocessError):
        pass  # Presentation must never change the recovery result.


def export(source: Path, destination: Path, resume=None) -> tuple[int, int]:
    import sqlite3
    if source.is_symlink() or not source.is_file():
        raise ValueError("Select a local ZiVoice database")
    db = sqlite3.connect(source.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("BEGIN")
        if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise ValueError("Database integrity check failed")
        raw, = db.execute("SELECT body FROM profile WHERE id=1").fetchone()
        profile = json.loads(raw)
        if profile["records"] or "preferences" not in profile:
            raise ValueError("Unknown profile schema")
        for uid, body in db.execute("SELECT id,body FROM history ORDER BY position DESC"):
            record = json.loads(body)
            if record["id"] != uid:
                raise ValueError("Record identity mismatch")
            profile["records"].append(record)
        # Roll back only the currently visible workspace. Keep inactive account
        # profiles and cloud bookkeeping inside the original database.
        private = {key: profile.pop(key) for key in ("syncLedger", "inactiveProfile") if key in profile}
        if resume is not None:
            with resume.open("xb") as f:
                f.write(json.dumps(private).encode())
                f.flush()
                os.fsync(f.fileno())
        result = json.dumps(profile, ensure_ascii=False, allow_nan=False,
                            separators=(",", ":")).encode()
        if json.loads(result) != profile:
            raise ValueError("Export validation failed")
    finally:
        db.close()
    fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as out:
        out.write(result)
        out.flush()
        os.fsync(out.fileno())
    if destination.read_bytes() != result:
        raise ValueError("Export did not persist")
    return len(profile["records"]), len(profile["terms"])


def restore_profile(folder):
    base = folder.parent
    db = base / "profile-v1.sqlite3"
    if (folder / db.name).exists():
        require(not db.exists())
        (folder / db.name).rename(db)
    for name in ("state.json", ".sync-resume-v1"):
        if (folder / name).exists():
            os.replace(folder / name, base / name)
        elif (folder / (name + ".absent")).exists():
            (base / name).unlink(missing_ok=True)


def legacy_profile(base):
    require(base.resolve() == base and base.stat().st_uid == os.getuid())
    db = base / "profile-v1.sqlite3"
    require(db.is_file() and not db.is_symlink())
    folder = Path(tempfile.mkdtemp(prefix="before-rollback-", dir=base))
    legacy, resume = base / "state.json", base / ".sync-resume-v1"
    def stamp(path):
        require(not path.is_symlink())
        if not path.exists():
            return None
        st = path.stat()
        require(path.is_file() and st.st_uid == os.getuid())
        return st.st_ino, st.st_size, st.st_mtime_ns
    def snapshot():
        for suffix in ("-wal", "-journal", "-shm"):
            require(not db.with_name(db.name + suffix).exists())
        return [stamp(path) for path in (db, legacy, resume)]
    before = snapshot()
    export(db, folder / "export.json", folder / "resume")
    for path in (legacy, resume):
        if path.exists():
            os.link(path, folder / path.name)
        else:
            (folder / (path.name + ".absent")).touch(mode=0o600)
    require(snapshot() == before)
    try:
        os.replace(folder / "resume", resume)
        os.replace(folder / "export.json", legacy)
        db.rename(folder / db.name)
    except Exception:
        restore_profile(folder)
        raise
    return folder


def activate(app, candidate, root, previous, expected, requested):
    # Never remove the only copy of either version. A live app always takes priority.
    backup = None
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
        elif expected[0] >= "202612270012" > requested[0]:
            backup = legacy_profile(Path.home() / "Library/Application Support/ZiVoice")
        exchange(app, previous)
        changed = True
        require(identity(app) == requested)
        boot(app, root)
    except Exception as failure:
        # If a person is using the new application, leave it running with a
        # valid manual rollback. Never exchange files under a live process.
        if changed and running(app):
            if isinstance(failure, BootFailure):
                failure.outcome = "应用仍在运行，为避免打断使用，未自动回退。"
            raise
        if changed:
            require(identity(previous) == expected)
            exchange(app, previous)
        if backup is not None:
            restore_profile(backup)
        if staged:
            previous.rename(candidate)
        if saved:
            earlier.rename(previous)
        if not running(app) and identity(app) == expected:
            try:
                boot(app, root, True)
            except Exception as recovery:
                reason = str(failure) if isinstance(failure, BootFailure) else "版本切换失败。"
                error = BootFailure(reason)
                error.outcome = "已还原原版本文件，但未确认启动成功。请手动打开 ZiVoice。"
                raise error from recovery
            if isinstance(failure, BootFailure):
                failure.outcome = "已恢复到 ZiVoice " + expected[1] + "，可以继续使用。"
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
            require(release["build"] == target and release["digest"] == digest, "版本已变化，请重新检查更新")
            require(shutil.disk_usage(base).free > release["size"] + 1500 * 1024**2, "可用空间不足")
            candidate = stage(release, root, progress)
            requested = target, release["version"]
        require(os.getppid() == parent)
        print('{"prepared":true}', flush=True)
        if sys.stdin.buffer.readline(16) != b"commit\n":
            return
        committed = True
        for _ in range(160):
            if os.getppid() != parent and not running(app):
                try:
                    activate(app, candidate, root, previous, expected, requested)
                except BootFailure as failure:
                    show_switch_failure(str(failure), getattr(failure, "outcome", "请检查当前版本后重试。"))
                    raise
                except Exception:
                    show_switch_failure("未能完成应用文件切换。", "请检查当前版本和磁盘空间后重试。")
                    raise
                return
            time.sleep(0.125)
        show_switch_failure("原应用未能及时退出。", "未切换版本，请结束当前任务后重试。")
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


def error_message(exc):
    if isinstance(exc, BootFailure):
        return str(exc)
    if isinstance(exc, (urllib.error.URLError, TimeoutError, ConnectionError, ssl.SSLCertVerificationError)):
        return failure_reason(exc) + "，请重试"
    if isinstance(exc, BlockingIOError):
        return "上次更新正在结束，请稍后重试"
    if isinstance(exc, ValueError) and str(exc).startswith(("请先把应用", "应用目录", "可用空间", "安装包", "服务器返回", "下载中断", "版本已变化")):
        return str(exc)
    if isinstance(exc, OSError) and exc.errno == 28:
        return "可用空间不足"
    return "更新包或签名验证失败，请重新检查更新"


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(json.dumps({"error":error_message(exc)}), flush=True)
        sys.exit(1)
