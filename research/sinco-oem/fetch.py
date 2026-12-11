#!/usr/bin/env python3
"""Download stock firmware for local analysis only. Never contacts a device."""
import argparse
import hashlib
import json
import pathlib
import tempfile
import urllib.request
import zipfile
from datetime import datetime, timezone

MANIFEST = pathlib.Path(__file__).with_name("sources.json")
MAX_BYTES = 128 * 1024 * 1024

def collect(entry, out):
    request = urllib.request.Request(entry["url"], headers={"User-Agent": "PocketUpdater-FirmwareResearch/1"})
    with tempfile.TemporaryFile() as temp:
        digest = hashlib.sha256()
        size = 0
        with urllib.request.urlopen(request, timeout=60) as response:
            final_url = response.geturl()
            if not final_url.startswith("https://"):
                raise ValueError("Non-HTTPS redirect")
            while chunk := response.read(65536):
                size += len(chunk)
                if size > MAX_BYTES:
                    raise ValueError("Package exceeds size limit")
                digest.update(chunk)
                temp.write(chunk)
        if size == 0:
            raise ValueError("Empty response")
        temp.seek(0)
        prefix = temp.read(256)
        if prefix.lstrip().lower().startswith((b"<", b"{")):
            raise ValueError("Response looks like HTML/XML/JSON, not firmware")
        sha = digest.hexdigest()
        if entry.get("sha256") and entry["sha256"] != sha:
            raise ValueError("Pinned SHA-256 mismatch")
        if entry.get("bytes") is not None and entry["bytes"] != size:
            raise ValueError("Pinned size mismatch")
        suffix = ".zip" if entry["url"].lower().endswith(".zip") else ".fwsc"
        members = []
        if suffix == ".zip":
            temp.seek(0)
            with zipfile.ZipFile(temp) as archive:
                members = [{"name": i.filename, "size": i.file_size, "crc32": f"{i.CRC:08x}"} for i in archive.infolist()]
        path = out / (entry["id"] + "-" + sha + suffix)
        temp.seek(0)
        if not path.exists():
            with path.open("xb") as file:
                while chunk := temp.read(65536):
                    file.write(chunk)
        elif hashlib.sha256(path.read_bytes()).hexdigest() != sha:
            raise ValueError("Existing cached file does not match hash")
        return {"id": entry["id"], "source": entry["url"], "final_url": final_url,
                "advertised_version": entry["advertised_version"],
                "retrieved_utc": datetime.now(timezone.utc).isoformat(),
                "sha256": sha, "bytes": size, "file": path.name,
                "prefix_hex": prefix[:32].hex(), "zip_members": members,
                "status": "downloaded-unvalidated", "crossflash": "blocked"}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=pathlib.Path, default=pathlib.Path.home() / ".cache" / "sinco-oem")
    parser.add_argument("--id", action="append", help="Package ID (repeatable); default all")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    entries = json.loads(MANIFEST.read_text())["packages"]
    if args.list:
        for entry in entries:
            print(entry["id"], entry["advertised_version"], entry["url"])
        return 0
    if args.id and set(args.id) - {e["id"] for e in entries}:
        parser.error("Unknown package ID")
    args.out.mkdir(parents=True, exist_ok=True)
    records = []
    failed = False
    for entry in entries:
        if args.id and entry["id"] not in args.id:
            continue
        try:
            result = collect(entry, args.out)
            print(result["id"], result["sha256"], result["bytes"])
        except Exception as exc:
            failed = True
            result = {"id": entry["id"], "source": entry["url"], "status": "failed", "error": str(exc)}
            print(entry["id"], result["error"])
        records.append(result)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    report = args.out / ("acquisition-" + stamp + ".json")
    report.write_text(json.dumps(records, indent=2) + "\n")
    print("Report:", report)
    return int(failed)

if __name__ == "__main__":
    raise SystemExit(main())
