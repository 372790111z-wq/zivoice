#!/usr/bin/env python3
"""Prepare private, pinned Apple Silicon runtimes without touching user app data."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile

from install_support import (InstallError, audit_binary, clean_env, digest, fetch_asset,
                             install_lock, install_models, install_venv, json_write,
                             managed, model_status, native_contract, native_directory,
                             native_valid, requirements, run, runtime_valid, safe_extract,
                             validate_entry)

REPO = Path(__file__).resolve().parent.parent
DEFAULT_DATA = Path.home() / "Library/Application Support/ZiVoice"


def platform_check():
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise InstallError("Run from a native Apple Silicon terminal; Intel/Rosetta is unsupported")
    version = subprocess.check_output(["/usr/bin/sw_vers", "-productVersion"], text=True).strip()
    if int(version.split(".")[0]) < 27:
        raise InstallError("This pinned installation targets macOS27 or later")
    subprocess.run(["/usr/bin/xcode-select", "-p"], check=True, stdout=subprocess.DEVNULL)
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--show-sdk-version"], text=True).strip()
    if int(sdk.split(".")[0]) < 27:
        raise InstallError("Install the macOS27 Command Line Tools/SDK before building")
    return {"architecture": "arm64", "macOS": version, "sdk": sdk,
            "targetMachines": ["M4/16GB/macOS27", "M6/32GB/macOS27"],
            "physicalTargetAcceptance": "Not established by installer checks on a different Mac"}


def find_python(explicit=None):
    options = [explicit] if explicit else [shutil.which("python3.12"),
                "/opt/homebrew/bin/python3.12",
                "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12"]
    for candidate in options:
        if not candidate or not os.access(candidate, os.X_OK):
            continue
        probe = subprocess.run([candidate, "-I", "-B", "-c",
                                "import sys,platform; assert sys.version_info[:2]==(3,12) and platform.machine()=='arm64'"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=clean_env())
        if probe.returncode == 0:
            return Path(candidate).absolute()
    raise InstallError("Native Python3.12 missing. Install from python.org or run brew install python@3.12; then retry. Do not copy another Mac's venv.")


def native_lock(repo):
    lock = json.loads((Path(repo) / "install/native.lock.json").read_text())
    if lock.get("schema") != 1 or lock.get("buildContract") != 1:
        raise InstallError("Unsupported native build lock")
    for name in ("whisper", "llama"):
        entry = lock["sources"][name]
        validate_entry(entry)
        if entry["revision"] not in entry["url"]:
            raise InstallError("Native source URL must contain its fixed commit")
    return lock


def apply_llama_patch(repo, source, build_log=None):
    patch = Path(repo) / "native/llama-elastic.patch"
    run(["/usr/bin/patch", "-d", source, "-p1", "-F", "0", "-f", "-i", patch.resolve()], build_log)


def binary_from(directory, name):
    matches = [p for p in Path(directory).rglob(name) if p.is_file() and os.access(p, os.X_OK)]
    if len(matches) != 1:
        raise InstallError("Expected one built native executable: " + name)
    return matches[0]


def install_native(repo, data, cmake, jobs=4):
    repo, data = Path(repo), Path(data)
    final = native_directory(repo, data)
    if native_valid(repo, data):
        print("Reusing verified static native runtime", flush=True)
        return final
    if final.exists():
        raise InstallError("Existing native runtime failed validation; preserved: " + str(final))
    lock = native_lock(repo)
    cache = managed(data, "Runtimes/cache/sources")
    cache.mkdir(parents=True, exist_ok=True, mode=0o700)
    archives = {}
    for name, entry in lock["sources"].items():
        target = managed(cache, entry["path"])
        print("Preparing fixed source: " + name, flush=True)
        fetch_asset(entry, target)
        archives[name] = target
    work_parent = managed(data, "Runtimes/cache/builds")
    work_parent.mkdir(parents=True, exist_ok=True)
    final.parent.mkdir(parents=True, exist_ok=True)
    # Unique work tree; a failed configure/build never publishes a runtime.
    with tempfile.TemporaryDirectory(prefix="native-", dir=work_parent) as temporary:
        work = Path(temporary)
        for name, archive in archives.items():
            safe_extract(archive, work / (name + "-source"))
        # Patch only the clean temporary tree from the pinned, verified archive.
        apply_llama_patch(repo, work / "llama-source", build_log=managed(data, "Runtimes/cache/native-build.log"))
        common = ["-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_OSX_ARCHITECTURES=arm64",
                  "-DCMAKE_OSX_DEPLOYMENT_TARGET=27.0", "-DFETCHCONTENT_FULLY_DISCONNECTED=ON"]
        build_log = managed(data, "Runtimes/cache/native-build.log")
        whisper_build, llama_build = work / "whisper-build", work / "llama-build"
        environment = clean_env()
        environment.update({"GIT_CEILING_DIRECTORIES": str(work), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
        run([cmake, "-S", repo / "native", "-B", whisper_build,
             "-DWHISPER_SOURCE_DIR=" + str(work / "whisper-source")] + common + lock["whisperCMake"], build_log, environment)
        run([cmake, "--build", whisper_build, "--parallel", str(jobs), "--target", "zivoice-asr-worker", "whisper-cli"], build_log, environment)
        run([cmake, "-S", work / "llama-source", "-B", llama_build] + common + lock["llamaCMake"], build_log, environment)
        run([cmake, "--build", llama_build, "--parallel", str(jobs), "--target", "llama-server"], build_log, environment)
        staged = work / "runtime"
        (staged / "bin").mkdir(parents=True)
        binaries = {}
        for name, directory in [("zivoice-asr-worker", whisper_build), ("whisper-cli", whisper_build), ("llama-server", llama_build)]:
            source = binary_from(directory, name)
            destination = staged / "bin" / name
            shutil.copy2(source, destination)
            dependencies = audit_binary(destination)
            binaries[name] = {"bytes": destination.stat().st_size, "sha256": digest(destination),
                              "systemDependencies": dependencies}
        # Keep upstream notices next to redistributed static executables.
        for name in ("whisper", "llama"):
            source = work / (name + "-source")
            for p in source.rglob("*"):
                if p.is_file() and p.name.upper().startswith(("LICENSE", "COPYING", "NOTICE")):
                    target = staged / "licenses" / name / p.relative_to(source)
                    target.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(p, target)
        json_write(staged / "manifest.json", {"contract": native_contract(repo), "schema": 1,
                   "architecture": "arm64", "deploymentTarget": "27.0", "binaries": binaries,
                   "sources": lock["sources"], "metal": "embedded static backend; no global ggml plugins"})
        staged.rename(final)
    if not native_valid(repo, data):
        raise InstallError("Published runtime failed post-build audit")
    return final


def status(repo, data, python=None):
    result = {"platform": platform_check(), "dataDirectory": str(data),
              "models": model_status(repo, data)}
    try:
        result["python312"] = str(find_python(python))
    except InstallError as error:
        result["python312"] = None; result["pythonIssue"] = str(error)
    result["asrRuntimeValid"] = runtime_valid(Path(data) / "Runtimes/qwen3-asr/venv/bin/python", Path(repo) / "install/asr-requirements.lock")
    result["nativeRuntimeValid"] = native_valid(repo, data)
    result["readyForBuild"] = all(x["valid"] for x in result["models"]) and result["asrRuntimeValid"] and result["nativeRuntimeValid"]
    result["signing"] = "Build requires an explicit existing local codesigning identity; no certificate or trust is created"
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="Read-only full installation check (default)")
    mode.add_argument("--install", action="store_true", help="Install pinned private runtimes and models; no app data/permissions changes")
    mode.add_argument("--verify-models", action="store_true", help="Read-only full model SHA256 validation")
    parser.add_argument("--python", help="Existing native Python3.12 executable")
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA, help="Preparation root; nondefault roots are for staging/tests, not an app preference override")
    parser.add_argument("--model-cache", type=Path, help="Read-only import from a previously downloaded Models directory")
    parser.add_argument("--jobs", type=int, default=4, choices=range(1, 9), metavar="1..8")
    args = parser.parse_args(argv)
    data = args.data_dir.expanduser().absolute()
    try:
        if data.is_symlink():
            raise InstallError("Preparation root cannot be a symlink")
        if args.verify_models:
            result = model_status(REPO, data)
            print(json.dumps({"models": result}, indent=2))
            return 0 if all(x["valid"] for x in result) else 1
        if not args.install:
            result = status(REPO, data, args.python)
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return 0 if result["readyForBuild"] else 1
        observed = platform_check()
        python = find_python(args.python)
        native_lock(REPO)
        # Validate locks before any install writes or package/source execution.
        requirements(REPO / "install/asr-requirements.lock")
        requirements(REPO / "install/build-tools.lock")
        models_before = model_status(REPO, data)
        for model in models_before:
            if not model["valid"] and managed(data, "Models/" + model["path"]).exists():
                raise InstallError("Existing model is incompatible or damaged; preserved before installation: " + model["path"])
        ancestor = data
        while not ancestor.exists():
            ancestor = ancestor.parent
        if shutil.disk_usage(ancestor).free < 8 * 1024 ** 3:
            raise InstallError("Keep at least8GiB free for models, wheel cache and static builds")
        print("Installing only under " + str(data) + "; no history/key/permission/app replacement", flush=True)
        with install_lock(data):
            tools_python = install_venv(python, managed(data, "Runtimes/build-tools/venv"),
                                        REPO / "install/build-tools.lock", managed(data, "Runtimes/cache/wheels"))
            cmake = tools_python.parent / "cmake"
            native = install_native(REPO, data, cmake, args.jobs)
            install_venv(python, managed(data, "Runtimes/qwen3-asr/venv"),
                         REPO / "install/asr-requirements.lock", managed(data, "Runtimes/cache/wheels"))
            models = install_models(REPO, data, args.model_cache)
            result = {"platform": observed, "nativeRuntime": str(native), "models": models,
                      "asrDependencies": "all pinned versions + pip check passed", "appBuilt": False,
                      "next": "Run scripts/build.sh with an explicit local signing identity, then self-test and --local-install-check"}
            json_write(managed(data, "Runtimes/install-result.json"), result)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except (InstallError, subprocess.CalledProcessError, OSError, ValueError, KeyError, tarfile.TarError) as error:
        print("ZiVoice setup stopped: " + str(error) + "\nExisting models, history, keys and app were not replaced.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
