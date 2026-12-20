#!/usr/bin/env python3
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile
import build_hush as b


FIXTURE_COMMIT = "a" * 40


class BuilderTests(unittest.TestCase):
    def test_revision(self):
        with patch.object(b, "revision", return_value=FIXTURE_COMMIT):
            b.verify_pin(Path("unused"), FIXTURE_COMMIT)
            with self.assertRaises(ValueError):
                b.verify_pin(Path("unused"), "main")
        with patch.object(b, "revision", return_value="0" * 40):
            with self.assertRaises(ValueError):
                b.verify_pin(Path("unused"), FIXTURE_COMMIT)

    def test_bundle(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            web = root / "web"
            web.mkdir()
            for name in b.FILES:
                (web / name).write_bytes(b"\x00asm\x01\x00\x00\x00" if name.endswith(".wasm") else b"test fixture")
            (web / "private.fwsc").write_bytes(b"must not be included")
            license = root / "license"
            license.write_text("fixture license")
            out = root / "out"
            artifact = b.package(web, license, license, out, "fixture emcc", FIXTURE_COMMIT)
            with zipfile.ZipFile(artifact) as z:
                self.assertIsNone(z.testzip())
                self.assertNotIn("private.fwsc", z.namelist())
                for line in z.read("SHA256SUMS").decode().splitlines():
                    digest, name = line.split("  ", 1)
                    self.assertEqual(hashlib.sha256(z.read(name)).hexdigest(), digest)
            self.assertTrue(artifact.with_suffix(".zip.sha256").read_text().startswith(hashlib.sha256(artifact.read_bytes()).hexdigest()))
            (web / "hush.wasm").write_bytes(b"not wasm")
            with self.assertRaises(ValueError):
                b.package(web, license, license, out, "fixture emcc", FIXTURE_COMMIT)
            (web / "hush.wasm").unlink()
            (web / "hush.wasm").symlink_to(license)
            with self.assertRaises(ValueError):
                b.package(web, license, license, out, "fixture emcc", FIXTURE_COMMIT)


if __name__ == "__main__":
    unittest.main()
