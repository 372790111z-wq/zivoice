#!/usr/bin/env python3
"""Build a signed app with audited private static runtimes; never replace a running app."""
from __future__ import annotations
import argparse
import ctypes
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from install_support import InstallError, audit_binary, clean_env, digest, native_directory, native_valid
from setup_mac import DEFAULT_DATA, REPO, platform_check


def signing_identity(value):
    if not value or value == "-":
        raise InstallError("Specify an existing stable identity with ZIVOICE_CODESIGN_IDENTITY or --signing-identity. List identities with security find-identity -v -p codesigning. No ad-hoc fallback or automatic certificate creation.")
    listing = subprocess.check_output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
    identities = re.findall(r'\d+\)\s+([A-Fa-f0-9]{40})\s+"([^"\n]+)"', listing)
    matching = [sha for sha, name in identities if value == name or value.upper() == sha.upper()]
    if len(matching) != 1:
        raise InstallError("The specified signing identity is missing or ambiguous; choose its exact certificate SHA1")
    return matching[0]


def running_app(output):
    # Compare kernel executable paths, not argv spelling: ../ or a symlinked
    # parent must not bypass protection of an already running application.
    result = subprocess.run(["/usr/bin/pgrep", "-u", str(os.getuid()), "-x", "ZiVoice"], capture_output=True, text=True)
    if result.returncode == 1:
        return False
    if result.returncode != 0:
        raise InstallError("Cannot inspect target process state; existing app preserved")
    library = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    library.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    expected = (Path(output) / "Contents/MacOS/ZiVoice").resolve()
    for pid in result.stdout.split():
        buffer = ctypes.create_string_buffer(4096)
        if library.proc_pidpath(int(pid), buffer, len(buffer)) <= 0:
            # A process may have exited since pgrep. Any other unreadable state
            # remains unknown, rather than permission to overwrite a live app.
            if ctypes.get_errno() == 3:  # ESRCH
                continue
            raise InstallError("Cannot resolve a ZiVoice process path; existing app preserved")
        if Path(os.fsdecode(buffer.value)).resolve() == expected:
            return True
    return False


def sources(repo):
    files = list((repo / "native").glob("*.swift"))
    files += [repo / p for p in ("native/WhisperWorker.cpp", "native/llama-elastic.patch", "scripts/setup_mac.py", "native/CMakeLists.txt", "native/Info.plist",
                               "native/qwen_asr_worker.py", "native/bootstrap_worker.py", "native/update_worker.py", "scripts/install_support.py", "install/native.lock.json", "install/models.lock.json",
                               "install/asr-requirements.lock", "install/build-tools.lock", "install/python-standalone.lock.json", "scripts/package_self_use.py",
                               "web/index.html", "web/app.js", "web/app.css", "web/product.css", "web/setup.js", "web/setup.css",
                               "native/Resources/ZiVoice.svg", "scripts/render_brand.swift")]
    return {str(p.relative_to(repo)): digest(p) for p in sorted(files)}


def build(args):
    platform_check()
    requested = args.output.expanduser()
    if requested.is_symlink():
        raise InstallError("App output cannot be a symlink")
    output = requested.resolve()
    if output.suffix != ".app":
        raise InstallError("Build output must have an .app suffix")
    if any(p.suffix == ".app" for p in output.parents):
        raise InstallError("Nested app output is unsupported; parent application preserved")
    if running_app(output):
        raise InstallError("Target app is running. Quit it yourself, or use --output for a separate candidate; no process was stopped.")
    if output.exists():
        try:
            info = plistlib.loads((output / "Contents/Info.plist").read_bytes())
        except (OSError, ValueError, plistlib.InvalidFileException):
            raise InstallError("Unrecognized existing output preserved; choose a new .app path")
        if info.get("CFBundleIdentifier") != "com.zivoice.desktop":
            raise InstallError("Existing output is not ZiVoice; preserved")
    identity = signing_identity(args.signing_identity)
    if not native_valid(REPO, args.data_dir):
        raise InstallError("Pinned static runtimes missing or modified. Run scripts/setup-mac.sh --install first.")
    prefix = native_directory(REPO, args.data_dir)
    if args.check:
        print(json.dumps({"ready": True, "output": str(output), "nativeRuntime": str(prefix),
                          "identitySHA1": identity, "scope": "Read-only build preflight"}, indent=2))
        return
    frozen = sources(REPO)
    output.parent.mkdir(parents=True, exist_ok=True)
    cache = REPO / "build/module-cache"
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".zivoice-bundle-", dir=output.parent) as work:
        app = Path(work) / "ZiVoice.app"
        macos, resources = app / "Contents/MacOS", app / "Contents/Resources"
        macos.mkdir(parents=True)
        (resources / "web").mkdir(parents=True)
        subprocess.run(["/usr/bin/xcrun", "swift", str(REPO / "scripts/render_brand.swift"),
                        str(REPO / "native/Resources/ZiVoice.svg"), str(resources)], check=True, env=clean_env())
        subprocess.run(["/usr/bin/iconutil", "-c", "icns", str(resources / "ZiVoice.iconset"),
                        "-o", str(resources / "ZiVoice.icns")], check=True)
        shutil.rmtree(resources / "ZiVoice.iconset")
        (resources / "ZiVoice-preview.png").unlink()
        shutil.copy2(REPO / "native/Resources/ZiVoice.svg", resources / "ZiVoice.svg")
        command = ["/usr/bin/xcrun", "swiftc", "-swift-version", "5", "-O", "-module-name", "ZiVoice",
                   "-module-cache-path", str(cache), "-target", "arm64-apple-macosx27.0"]
        command += [str(p) for p in sorted((REPO / "native").glob("*.swift"))]
        command += ["-o", str(macos / "ZiVoice")]
        for framework in ("AppKit", "WebKit", "AVFoundation", "Speech", "CoreAudio", "Security", "ServiceManagement"):
            command += ["-framework", framework]
        subprocess.run(command, check=True, env=clean_env())
        for name in ("zivoice-asr-worker", "llama-server", "whisper-cli"):
            shutil.copy2(prefix / "bin" / name, macos / name)
            audit_binary(macos / name)
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp=none", str(macos / name)], check=True)
        shutil.copytree(prefix / "licenses", resources / "licenses")
        packaged_runtime = json.loads((prefix / "manifest.json").read_text())
        for name, entry in packaged_runtime["binaries"].items():
            entry["sourceSHA256"] = entry["sha256"]
            entry["sha256"] = digest(macos / name)
            entry["bytes"] = (macos / name).stat().st_size
        (resources / "native-runtime.json").write_text(json.dumps(packaged_runtime, indent=2) + "\n")
        for name in ("models.lock.json", "asr-requirements.lock", "native.lock.json", "build-tools.lock"):
            shutil.copy2(REPO / "install" / name, resources / name)
        shutil.copy2(REPO / "native/qwen_asr_worker.py", resources / "qwen_asr_worker.py")
        for name in ("bootstrap_worker.py","update_worker.py"):
            shutil.copy2(REPO / "native" / name, resources / name)
        shutil.copy2(REPO / "scripts/install_support.py", resources / "install_support.py")
        shutil.copy2(REPO / "native/Resources/ZiVoice.svg", resources / "web/ZiVoice.svg")
        for name in ("index.html", "app.js", "app.css", "product.css", "setup.js", "setup.css"):
            shutil.copy2(REPO / "web" / name, resources / "web" / name)
        info = plistlib.loads((REPO / "native/Info.plist").read_bytes())
        import re as _re, os as _os
        project, key = (_os.environ.get(k) for k in ("ZV_PROJECT", "ZV_PUBLIC_KEY"))
        if project or key:
            if not (_re.fullmatch(r"[a-z0-9]{20}", project or "") and
                    _re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]{16,160}", key or "")):
                raise ValueError("Invalid ZiVoice public project configuration")
            info.update(ZVProject=project, ZVPublicKey=key)
        info["LSMinimumSystemVersion"] = "27.0"
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        manifest = {"schema": 1, "architecture": "arm64", "minimumMacOS": "27.0", "sourceSHA256": frozen,
                    "runtimeContract": json.loads((prefix / "manifest.json").read_text())["contract"],
                    "scope": "Built artifacts, not microphone/editor/target-device acceptance"}
        (resources / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        if sources(REPO) != frozen:
            raise InstallError("Source changed during build; existing app preserved")
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--identifier", "com.zivoice.desktop",
                        "--timestamp=none", str(app)], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
        if running_app(output):
            raise InstallError("Target app started during build; existing app preserved")
        backup = None
        if output.exists():
            if not output.is_dir():
                raise InstallError("Existing output is not an app directory; preserved")
            previous = output.parent / "previous"
            if previous.is_symlink():
                raise InstallError("Backup directory is a symlink; existing app preserved")
            previous.mkdir(exist_ok=True)
            stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
            backup = previous / (output.stem + "-" + stamp + "-" + uuid.uuid4().hex[:8] + ".app")
            output.rename(backup)
        try:
            app.rename(output)
        except OSError:
            if backup is not None and not output.exists():
                backup.rename(output)
            raise
    print(str(output))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Read-only build preflight")
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA, help="Location used by setup-mac.sh")
    parser.add_argument("--output", type=Path, default=REPO / "build/ZiVoice.app")
    parser.add_argument("--signing-identity", default=os.getenv("ZIVOICE_CODESIGN_IDENTITY"))
    args = parser.parse_args()
    try:
        build(args)
        return 0
    except (InstallError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print("ZiVoice build stopped: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
