#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Fetch pinned backup dependencies at build time, never from the app UI."""
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import urllib.parse
import urllib.request
import zipfile


def download(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        data = response.read(25 * 1024 * 1024 + 1)
    if len(data) > 25 * 1024 * 1024:
        raise RuntimeError("Dependency exceeds the build download limit")
    return data


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit("Usage: build_support.py DESTINATION [arm64|x86_64|universal]")
    architecture = sys.argv[2] if len(sys.argv) == 3 else "universal"
    platforms = {"arm64": "macosx_11_0_arm64.whl", "x86_64": "macosx_10_9_x86_64.whl"}
    if architecture not in (*platforms, "universal"):
        raise SystemExit("Unsupported backup library architecture: " + architecture)
    expected_architectures = list(platforms) if architecture == "universal" else [architecture]
    destination = Path(sys.argv[1])
    destination.mkdir(parents=True, exist_ok=True)
    licences = destination / "Licences"
    licences.mkdir(exist_ok=True)
    records = []

    def wheel(package, version, suffix):
        metadata = json.loads(download("https://pypi.org/pypi/%s/%s/json" % (package, version)))
        candidates = [entry for entry in metadata["urls"] if entry["filename"].endswith(suffix)]
        if len(candidates) != 1:
            raise RuntimeError("Pinned wheel unavailable: " + package + suffix)
        item = candidates[0]
        parsed = urllib.parse.urlparse(item["url"])
        if parsed.scheme != "https" or parsed.hostname != "files.pythonhosted.org":
            raise RuntimeError("Unexpected dependency download host")
        data = download(item["url"])
        if hashlib.sha256(data).hexdigest() != item["digests"]["sha256"]:
            raise RuntimeError("Wheel digest mismatch")
        records.append(dict(package=package, version=version, filename=item["filename"], sha256=item["digests"]["sha256"]))
        return zipfile.ZipFile(io.BytesIO(data))

    with wheel("pyusb", "1.3.1", "py3-none-any.whl") as archive:
        for entry in archive.namelist():
            if entry.startswith("usb/") and not entry.endswith("/"):
                relative = Path(entry)
                if ".." in relative.parts:
                    raise RuntimeError("Unsafe package path")
                target = destination / "Python" / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(entry))
        names = [name for name in archive.namelist() if name.endswith(("LICENSE", "LICENSE.txt", "LICENSE.rst"))]
        if not names:
            raise RuntimeError("PyUSB licence missing")
        (licences / "PyUSB-LICENSE.txt").write_bytes(archive.read(names[0]))
    libraries = []
    for arch in expected_architectures:
        platform = platforms[arch]
        with wheel("libusb-package", "1.0.30.1", platform) as archive:
            names = [name for name in archive.namelist() if name.endswith(".dylib")]
            if len(names) != 1:
                raise RuntimeError("Expected one libusb shared library per wheel")
            target = destination / ("libusb-" + platform + ".dylib")
            target.write_bytes(archive.read(names[0]))
            libraries.append(target)
    dylib = destination / "libusb-1.0.dylib"
    if architecture == "universal":
        subprocess.run(["xcrun", "lipo", "-create", *map(str, libraries), "-output", str(dylib)], check=True)
        for library in libraries:
            library.unlink()
    else:
        # Keep the original thin wheel binary; do not download or merge the other slice.
        libraries[0].replace(dylib)
    actual_architectures = subprocess.check_output(
        ["xcrun", "lipo", str(dylib), "-archs"], text=True
    ).strip().split()
    if sorted(actual_architectures) != sorted(expected_architectures):
        raise RuntimeError("Unexpected libusb architectures: " + " ".join(actual_architectures))
    records.append(dict(package="bundled-libusb", architectures=actual_architectures,
                        unsigned_sha256=hashlib.sha256(dylib.read_bytes()).hexdigest()))
    # Include corresponding libusb source and its LGPL text with the dynamic library.
    source_url = "https://github.com/libusb/libusb/archive/87a55632db62c9bdc58cd31d3ccfa673f1bb017f.tar.gz"
    source = download(source_url)
    source_directory = destination / "Source"
    source_directory.mkdir(exist_ok=True)
    (source_directory / "libusb-1.0.30.tar.gz").write_bytes(source)
    with tarfile.open(fileobj=io.BytesIO(source), mode="r:gz") as archive:
        names = [entry for entry in archive.getmembers() if entry.name.endswith("/COPYING") and entry.isfile()]
        if not names:
            raise RuntimeError("libusb LGPL text missing")
        (licences / "libusb-COPYING.txt").write_bytes(archive.extractfile(names[0]).read())
    records.append(dict(package="libusb-source", revision="87a55632db62c9bdc58cd31d3ccfa673f1bb017f", sha256=hashlib.sha256(source).hexdigest()))
    url = "https://raw.githubusercontent.com/kagaimiq/jl-uboot-tool/adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a/data/loaderblobs/usb/wl82loader.bin"
    reader = download(url)
    digest = hashlib.sha1(b"blob " + str(len(reader)).encode() + b"\0" + reader).hexdigest()
    if len(reader) != 24064 or digest != "3b47cffaf7bd87f27163ca7bf0c7deb0c783ac87":
        raise RuntimeError("Pinned RAM reader failed its Git blob hash check")
    (destination / "wl82loader.bin").write_bytes(reader)
    for name in ("dump.py", "jl-uboot-tool-LICENSE.txt", "M-Flasher-LICENSE.txt", "FM1Kit-LICENSE.txt"):
        shutil.copyfile(Path(__file__).parent / name, destination / name)
    (destination / "DEPENDENCIES.json").write_text(json.dumps(records, indent=2))
    print("Bundled PyUSB 1.3.1, " + architecture + " libusb 1.0.30, licences/source and verified WL82 RAM reader.")


if __name__ == "__main__":
    main()
