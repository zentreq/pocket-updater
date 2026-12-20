#!/usr/bin/env python3
"""Build the exact private HUSH source revision; no device access or flashing."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

FILES = ("index.html", "panel.js", "worklet.js", "hush.wasm")
HERE = Path(__file__).resolve().parent


def run(*args, cwd=None):
    subprocess.run(args, cwd=cwd, check=True)


def revision(source):
    return subprocess.check_output(["git", "-C", str(source), "rev-parse", "HEAD"], text=True).strip()


def verify_pin(source, commit):
    if not re.fullmatch(r"[a-f0-9]{40}", commit) or revision(source) != commit:
        raise ValueError("Source must match the reviewed full commit ID")


def package(web, license_file, font_license, out, emcc_version, commit):
    """Only package tested browser files; never include target images or credentials."""
    content = {}
    for name in FILES:
        p = web / name
        if p.is_symlink() or not p.is_file() or not p.stat().st_size:
            raise ValueError(f"Missing or invalid build output: {name}")
        content[name] = p.read_bytes()
    if content["hush.wasm"][:8] != b"\x00asm\x01\x00\x00\x00":
        raise ValueError("Invalid WebAssembly header")
    for name, path in [("LICENSE", license_file), ("Spleen-LICENSE.txt", font_license),
                       ("serve.py", HERE / "serve.py"), ("README.txt", HERE / "BUNDLE.txt")]:
        content[name] = path.read_bytes()
    content["BUILD.json"] = (json.dumps({"commit": commit,
        "emcc": emcc_version, "test": "Node actual-WASM smoke passed before packaging",
        "radio": "mock", "hardware": "not emulated"}, indent=2) + "\n").encode()
    content["SHA256SUMS"] = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
        for name, data in sorted(content.items())).encode()
    out.mkdir(parents=True, exist_ok=True)
    target = out / "hush-browser-simulator.zip"
    with tempfile.NamedTemporaryFile(dir=out, suffix=".zip", delete=False) as f:
        tmp = Path(f.name)
    try:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as z:
            for name, data in sorted(content.items()):
                z.writestr(name, data)
        with zipfile.ZipFile(tmp) as z:
            if z.testzip() is not None or set(z.namelist()) != set(content):
                raise ValueError("ZIP verification failed")
            for name, data in content.items():
                if z.read(name) != data:
                    raise ValueError("ZIP content mismatch")
        tmp.replace(target)
    finally:
        tmp.unlink(missing_ok=True)
    target.with_suffix(".zip.sha256").write_text(hashlib.sha256(target.read_bytes()).hexdigest()
        + "  " + target.name + "\n", encoding="ascii")
    return target


def build(source, out, commit):
    verify_pin(source, commit)
    for tool in ("emcc", "node", "git", "make"):
        if not shutil.which(tool):
            raise RuntimeError(f"Required tool missing: {tool}")
    version = subprocess.check_output(["emcc", "--version"], text=True).splitlines()[0]
    with tempfile.TemporaryDirectory(prefix="hush-build-") as temp:
        root = Path(temp)
        archive = root / "source.tar"
        # Git archive ignores local edits, ignored vendor binaries and stale build outputs.
        run("git", "-C", str(source), "archive", "--format=tar", "-o", str(archive),
            commit, "firmware/hush", "firmware/src")
        with tarfile.open(archive) as tar:
            tar.extractall(root, filter="data")
        hush = root / "firmware/hush"
        run("make", "web-test", cwd=hush)
        for name in ("panel.js", "worklet.js"):
            run("node", "--check", str(hush / "build/web" / name))
        return package(hush / "build/web", HERE.parents[1] / "LICENSE", hush / "Spleen-LICENSE.txt", out, version, commit)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="Pocket FX checkout at pinned commit")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--commit", required=True, help="Reviewed full source commit ID")
    args = parser.parse_args()
    print(build(args.source.resolve(), args.out.resolve(), args.commit))
