#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Fetch the pinned arm64 libusb build (build time only).

This is the same libusb-package revision as Pocket Updater's existing
universal build_support.py; only its arm64 dylib is included here.
The upstream source revision and licence are bundled along with it.
"""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import time
import urllib.error
import sys
import tarfile
import urllib.parse
import urllib.request
import zipfile

VERSION = "1.0.30.1"
REVISION = "87a55632db62c9bdc58cd31d3ccfa673f1bb017f"
LIMIT = 25 * 1024 * 1024

def download(url):
    # GitHub-hosted macOS runners occasionally start with transient DNS failures.
    # Retry only network failures; all hash and host verification remains mandatory.
    for attempt in range(1, 6):
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                blob = response.read(LIMIT + 1)
            if len(blob) > LIMIT:
                raise RuntimeError("Dependency exceeds download limit")
            return blob
        except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
            if attempt == 5:
                raise RuntimeError(
                    "Cannot download pinned libusb dependency after 5 attempts: "
                    + urllib.parse.urlparse(url).hostname
                ) from exc
            delay = min(5 * attempt, 20)
            print(f"Dependency network error (attempt {attempt}/5): {exc}; retrying in {delay}s", file=sys.stderr, flush=True)
            time.sleep(delay)

def sha(blob):
    return hashlib.sha256(blob).hexdigest()

def one(items, label):
    if len(items) != 1:
        raise RuntimeError("Expected exactly one " + label)
    return items[0]

def main():
    dst = Path(sys.argv[1])
    dst.mkdir(parents=True, exist_ok=True)
    metadata = json.loads(download("https://pypi.org/pypi/libusb-package/" + VERSION + "/json"))
    package = one([i for i in metadata["urls"] if i["filename"].endswith("macosx_11_0_arm64.whl")], "pinned arm64 wheel")
    parsed = urllib.parse.urlparse(package["url"])
    if parsed.scheme != "https" or parsed.hostname != "files.pythonhosted.org":
        raise RuntimeError("Unexpected wheel host")
    wheel = download(package["url"])
    if sha(wheel) != package["digests"]["sha256"]:
        raise RuntimeError("Wheel SHA-256 mismatch")
    with zipfile.ZipFile(io.BytesIO(wheel)) as archive:
        dylib = one([n for n in archive.namelist() if n.endswith(".dylib")], "libusb dylib")
        (dst / "libusb-1.0.dylib").write_bytes(archive.read(dylib))
    archs = subprocess.check_output(["xcrun", "lipo", str(dst / "libusb-1.0.dylib"), "-archs"], text=True).strip()
    if archs != "arm64":
        raise RuntimeError("Unexpected libusb architecture: " + archs)

    source_url = "https://github.com/libusb/libusb/archive/" + REVISION + ".tar.gz"
    source = download(source_url)
    (dst / "libusb-1.0.30.tar.gz").write_bytes(source)
    with tarfile.open(fileobj=io.BytesIO(source), mode="r:gz") as archive:
        for suffix, filename in [("/libusb/libusb.h", "libusb.h"), ("/COPYING", "COPYING")]:
            member = one([m for m in archive.getmembers() if m.isfile() and m.name.endswith(suffix)], filename)
            (dst / filename).write_bytes(archive.extractfile(member).read())
    (dst / "DEPENDENCIES.json").write_text(json.dumps({
        "package": "libusb-package", "version": VERSION, "wheel": package["filename"],
        "wheel_sha256": sha(wheel), "dylib_sha256": sha((dst / "libusb-1.0.dylib").read_bytes()),
        "source_revision": REVISION, "source_url": source_url, "source_sha256": sha(source)
    }, indent=2) + "\n")
    print("Verified pinned arm64 libusb, bundled source/header and LGPL licence.")

if __name__ == "__main__":
    main()
