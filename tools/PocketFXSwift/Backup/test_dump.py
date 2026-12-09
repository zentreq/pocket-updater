#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
import hashlib
from contextlib import ExitStack
import json
from pathlib import Path
import struct
import tempfile
import sys
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import patch

import dump


class FakeUSBError(Exception):
    def __init__(self, message, code, errno=None):
        super().__init__(message)
        self.backend_error_code, self.errno = code, errno


class USBFixture:
    """Device ownership transitions, without a physical device or USB writes."""
    def __init__(self, claims=(), capture_error=None, *, root=True, platform="darwin"):
        self.claims, self.capture_error = list(claims), capture_error
        self.root, self.platform = root, platform
        self.calls, self.events = [], []
        class Interface(list):
            bInterfaceClass=8; bInterfaceSubClass=6; bInterfaceProtocol=0x50; bAlternateSetting=0; bInterfaceNumber=0
        interface=Interface([SimpleNamespace(bmAttributes=2,bEndpointAddress=0x81),SimpleNamespace(bmAttributes=2,bEndpointAddress=1)])
        self.device=SimpleNamespace(idVendor=dump.VID,idProduct=dump.PID,
            get_active_configuration=lambda:[interface],detach_kernel_driver=self.detach,
            attach_kernel_driver=lambda n:self.calls.append(('attach',n)),
            write=lambda *a,**k:self.forbidden_write())
        self.usb=ModuleType('usb'); self.util=ModuleType('usb.util'); self.core=ModuleType('usb.core')
        self.usb.util=self.util; self.usb.core=self.core; self.core.USBError=FakeUSBError
        self.util.ENDPOINT_TYPE_BULK=2; self.util.ENDPOINT_IN=0x80; self.util.ENDPOINT_OUT=0
        self.util.endpoint_type=lambda x:x & 3; self.util.endpoint_direction=lambda x:x & 0x80
        self.util.claim_interface=self.claim
        self.util.release_interface=lambda d,n:self.calls.append(('release',n))
        self.util.dispose_resources=lambda d:self.calls.append(('dispose',0))

    def forbidden_write(self):
        raise AssertionError("Claim/capture must not send USB payloads")

    def claim(self, device, number):
        self.calls.append(('claim',number))
        result=self.claims.pop(0) if self.claims else None
        if result is not None: raise result

    def detach(self, number):
        self.calls.append(('detach',number))
        if self.capture_error is not None: raise self.capture_error

    def __enter__(self):
        self.stack=ExitStack()
        for context in [patch.dict(sys.modules,{'usb':self.usb,'usb.util':self.util,'usb.core':self.core}),
                        patch.object(dump,'rom_devices',return_value=[self.device]),
                        patch.object(dump.sys,'platform',self.platform),
                        patch.object(dump.os,'geteuid',return_value=0 if self.root else 501),
                        patch.object(dump,'emit',side_effect=lambda e,**kw:self.events.append((e,kw)))]:
            self.stack.enter_context(context)
        self.sleep=self.stack.enter_context(patch.object(dump.time,'sleep'))
        return self

    def __exit__(self, *args):
        self.stack.__exit__(*args)


class FakeFlash:
    def __init__(self, *, different=False, uniform=False, short=False):
        self.flash_size = 1 << 19
        self.data = bytes(self.flash_size) if uniform else bytes(range(256)) * (self.flash_size // 256)
        self.calls, self.different, self.short = 0, different, short

    def read_flash(self, address, count):
        second = self.calls >= self.flash_size // dump.CHUNK
        self.calls += 1
        result = self.data[address:address + count]
        if self.different and second:
            result = bytes(byte ^ 1 for byte in result)
        return result[:-1] if self.short else result


class ProtocolFixture(dump.BulkOnly):
    def __init__(self, product="UBOOT1.00"):
        self.product, self.commands, self.flash_size = product, [], 0

    def transfer(self, command, size, outgoing=None):
        dump.check_command(command, size, outgoing is not None, self.flash_size)
        self.commands.append((command, size, outgoing))
        if command[0] == 0x12:
            return bytes(16) + self.product.encode().ljust(16, b" ") + b"1.00"
        if outgoing is not None:
            return b""
        if command[:2] == b"\xfc\x0a":
            return command[:2] + bytes([3, 0]) + (0xEF4013).to_bytes(4, "little") + bytes(8)
        return command[:2] + bytes(14)


class BackupTests(unittest.TestCase):
    def test_authorized_capture_is_specific_and_releases_the_target(self):
        with USBFixture([FakeUSBError("Access denied",-3,13)]) as fixture:
            with dump.USBSession(None,capture_rom=True): pass
        self.assertEqual(fixture.calls,[('claim',0),('detach',0),('claim',0),('release',0),('attach',0),('dispose',0)])
        with USBFixture() as fixture:
            fixture.device.idProduct=0xC755
            with self.assertRaises(dump.BackupError):
                dump.USBSession(None,capture_rom=True).__enter__()
        self.assertEqual(fixture.calls,[('dispose',0)])

    def test_available_interface_does_not_capture_or_wait(self):
        with USBFixture() as fixture:
            with dump.USBSession(None,capture_rom=True): pass
        self.assertEqual(fixture.calls,[('claim',0),('release',0),('dispose',0)])
        fixture.sleep.assert_not_called()
        self.assertEqual(fixture.events[-1][1]['details']['capture_result'],'not_needed')

    def test_capture_waits_for_mac_interface_and_recovers_from_other_error(self):
        denied=FakeUSBError("Access denied",-3,13)
        other=FakeUSBError("Other error",-99)
        busy=FakeUSBError("Busy",-6,16)
        with USBFixture([denied,other,busy,None]) as fixture:
            with dump.USBSession(None,capture_rom=True): pass
        self.assertEqual(fixture.calls.count(('claim',0)),4)
        self.assertEqual(fixture.calls.count(('detach',0)),1)
        self.assertEqual([x.args for x in fixture.sleep.call_args_list],[(0.1,)]*3)
        details=fixture.events[-1][1]['details']
        self.assertEqual(details['claim_attempts'],4)
        self.assertEqual(details['capture_result'],'succeeded')
        self.assertEqual(details['initial_claim_error']['backend_error_code'],-3)

    def test_exhausted_capture_retries_keep_last_error_and_release_capture(self):
        denied=FakeUSBError("Access denied",-3,13)
        other=FakeUSBError("Other error",-99)
        with USBFixture([denied]+[other]*30) as fixture:
            with self.assertRaises(dump.USBAccessError) as caught:
                dump.USBSession(None,capture_rom=True).__enter__()
        details=caught.exception.details
        self.assertEqual(details['backend_error_code'],-99)
        self.assertEqual(details['initial_claim_error']['backend_error_code'],-3)
        self.assertEqual(details['stage'],'claim USB interface')
        self.assertEqual(details['claim_attempts'],31)
        self.assertEqual(details['capture_result'],'succeeded')
        self.assertEqual(details['effective_uid'],0)
        self.assertEqual(fixture.sleep.call_count,30)
        self.assertEqual(fixture.calls[-2:],[('attach',0),('dispose',0)])
        self.assertNotIn(('release',0),fixture.calls)
        self.assertIn('Files & Folders',str(caught.exception))
        with tempfile.TemporaryDirectory() as name:
            dump.save_diagnostic(name,details)
            self.assertEqual(json.loads((Path(name)/'usb-diagnostic.json').read_text()),details)
            self.assertFalse((Path(name)/'manifest.json').exists())

    def test_failed_capture_is_not_treated_as_success_or_retried(self):
        for code in (-3,-5,-99):
            with self.subTest(code=code), USBFixture([FakeUSBError('Busy',-6)],FakeUSBError('Capture failed',code)) as fixture:
                with self.assertRaises(dump.USBAccessError) as caught:
                    dump.USBSession(None,capture_rom=True).__enter__()
                self.assertEqual(caught.exception.details['stage'],'capture ROM device from macOS driver')
                self.assertEqual(caught.exception.details['backend_error_code'],code)
                self.assertEqual(caught.exception.details['capture_result'],'failed')
                self.assertEqual(fixture.calls,[('claim',0),('detach',0),('dispose',0)])
                fixture.sleep.assert_not_called()

    def test_standard_backup_never_captures_or_retries_even_as_root(self):
        with USBFixture([FakeUSBError('Other error',-99)]) as fixture:
            with self.assertRaises(dump.USBAccessError) as caught:
                dump.USBSession(None).__enter__()
        self.assertEqual(fixture.calls,[('claim',0),('dispose',0)])
        self.assertEqual(caught.exception.details['capture_result'],'not_requested')
        fixture.sleep.assert_not_called()

    def test_capture_guard_blocks_claiming_without_authorization(self):
        for root,platform in [(False,'darwin'),(True,'linux')]:
            with self.subTest(root=root,platform=platform), USBFixture(root=root,platform=platform) as fixture:
                with self.assertRaises(dump.BackupError):
                    dump.USBSession(None,capture_rom=True).__enter__()
                self.assertEqual(fixture.calls,[('dispose',0)])

    def test_capture_does_not_retry_programming_errors(self):
        with USBFixture([ValueError('bad claim argument')]) as fixture:
            with self.assertRaises(dump.USBAccessError) as caught:
                dump.USBSession(None,capture_rom=True).__enter__()
        self.assertEqual(caught.exception.details['exception'],'ValueError')
        self.assertEqual(fixture.calls,[('claim',0),('dispose',0)])
        fixture.sleep.assert_not_called()

    def test_capture_is_rejected_without_mac_administrator_or_in_diagnostic_mode(self):
        for args in [['--diagnose','--capture-rom'],['--dump','--capture-rom']]:
            with patch.object(dump.sys,'platform','darwin'),patch.object(dump.os,'geteuid',return_value=501):
                with self.assertRaises(dump.BackupError): dump.main(args)
        with patch.object(dump.sys,'platform','darwin'),patch.object(dump.os,'geteuid',return_value=0):
            with self.assertRaises(dump.BackupError): dump.main(['--diagnose','--capture-rom'])

    def test_usb_failure_keeps_original_error_even_if_cleanup_fails(self):
        error = OSError(13, "Access denied")
        error.backend_error_code = -3
        def fail(*args): raise error
        def cleanup(*args): raise RuntimeError("cleanup also failed")
        usb = ModuleType("usb"); util = ModuleType("usb.util"); core = ModuleType("usb.core")
        usb.util = util; usb.core = core; core.USBError = FakeUSBError; util.dispose_resources = cleanup
        device = SimpleNamespace(get_active_configuration=fail)
        with patch.dict(sys.modules, {"usb":usb,"usb.util":util,"usb.core":core}), patch.object(dump,"rom_devices",return_value=[device]):
            with self.assertRaises(dump.USBAccessError) as caught:
                dump.USBSession(None).__enter__()
        details = caught.exception.details
        self.assertEqual(details["stage"], "read active USB configuration")
        self.assertEqual(details["errno"],13)
        self.assertEqual(details["backend_error_code"],-3)
        self.assertEqual(details["cleanup_error"],"cleanup also failed")
        self.assertIn("Access denied",str(caught.exception))

    def test_diagnostic_file_is_preserved_and_not_a_verified_backup(self):
        with tempfile.TemporaryDirectory() as name:
            details = dump.USBAccessError("claim USB interface",OSError(16,"Busy"),2).details
            dump.save_diagnostic(name,details)
            dump.save_diagnostic(name,{"changed":True})
            self.assertEqual(json.loads((Path(name)/"usb-diagnostic.json").read_text()),details)
            self.assertFalse((Path(name)/"manifest.json").exists())
            self.assertEqual((Path(name)/"usb-diagnostic.json").stat().st_mode & 0o777,0o600)

    def test_read_only_diagnosis_reports_access_failure_without_claiming(self):
        error = OSError(13,"Permission denied")
        error.backend_error_code = -3
        def fail(): raise error
        usb = ModuleType("usb"); util = ModuleType("usb.util")
        usb.util = util; util.dispose_resources = lambda device: None
        def forbidden(*args): raise AssertionError("Diagnosis must not claim USB or write to device")
        util.claim_interface = forbidden
        device = SimpleNamespace(get_active_configuration=fail,write=forbidden)
        events=[]
        with patch.dict(sys.modules,{"usb":usb,"usb.util":util}), patch.object(dump,"read_reader",return_value=b""), patch.object(dump,"backend",return_value=None), patch.object(dump,"rom_devices",return_value=[device]), patch.object(dump,"emit",side_effect=lambda event,**fields:events.append((event,fields))):
            self.assertEqual(dump.main(["--diagnose"]),0)
        report=events[0][1]["details"]
        self.assertEqual(report["rom_devices"],1)
        self.assertEqual(report["devices"][0]["access_error"]["backend_error_code"],-3)
        self.assertEqual(events[-1],("ready",{"diagnostic_only":True}))

    def test_known_crc_and_cbw_fixture(self):
        self.assertEqual(dump.crc16(b"123456789"), 0x31C3)
        expected = bytes.fromhex("55 53 42 43 04 03 02 01 24 00 00 00 80 00 06 12 00 00 00 24 00 00 00 00 00 00 00 00 00 00 00")
        self.assertEqual(dump.make_cbw(0x01020304, b"\x12\0\0\0\x24\0", 36, False), expected)

    def test_csw_rejects_bad_tag_signature_residue_status_and_short_data(self):
        good = struct.pack("<IIIB", 0x53425355, 9, 0, 0)
        dump.check_csw(good, 9)
        for data in [good[:-1], struct.pack("<IIIB", 0, 9, 0, 0), struct.pack("<IIIB", 0x53425355, 10, 0, 0), struct.pack("<IIIB", 0x53425355, 9, 1, 0), struct.pack("<IIIB", 0x53425355, 9, 0, 1)]:
            with self.assertRaises(dump.BackupError):
                dump.check_csw(data, 9)

    def test_flash_write_erase_key_write_and_out_of_bounds_commands_are_blocked(self):
        for opcode in [0xFB00, 0xFB01, 0xFB02, 0xFB04, 0xFC12, 0xFC0D]:
            for outgoing in [True, False]:
                with self.assertRaises(dump.BackupError):
                    dump.check_command(dump.cdb(opcode), 16, outgoing, 1 << 20)
        for address, count in [(0, 513), (1 << 20, 1), ((1 << 20) - 1, 2)]:
            with self.assertRaises(dump.BackupError):
                dump.check_command(dump.cdb(0xFD05, struct.pack(">IH", address, count)), count, False, 1 << 20)
        for address in [dump.RAM - 1, dump.RAM + dump.READER_SIZE]:
            with self.assertRaises(dump.BackupError):
                dump.check_command(dump.cdb(0xFB06, struct.pack(">IH", address, 512)), 512, True, 0)

    def test_reader_requires_exact_blob_and_rom_identity_before_ram_writes(self):
        reader = ProtocolFixture()
        with self.assertRaises(dump.BackupError):
            reader.start_reader(bytes(dump.READER_SIZE))
        self.assertEqual(reader.commands, [])
        blob = bytes(range(256)) * 94
        with patch.object(dump, "READER_BLOB", dump.git_blob(blob)):
            wrong = ProtocolFixture("NOT-UBOOT")
            with self.assertRaises(dump.BackupError):
                wrong.start_reader(blob)
            self.assertEqual(len(wrong.commands), 1)
            self.assertEqual(reader.start_reader(blob), 0xEF4013)
        self.assertEqual(reader.flash_size, 1 << 19)
        writes = [item for item in reader.commands if item[2] is not None]
        self.assertEqual(len(writes), 47)
        self.assertEqual(b"".join(item[2] for item in writes), blob)
        self.assertEqual({int.from_bytes(item[0][:2], "big") for item in reader.commands[1:]}, {0xFB06, 0xFB08, 0xFC09, 0xFC0A})

    def test_two_independent_full_reads_and_manifest(self):
        reader = FakeFlash()
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            manifest = dump.save_reads(reader, folder, "URM Tour FX_007", 0xEF4013, lambda *a, **k: None)
            self.assertEqual(reader.calls, 2 * reader.flash_size // dump.CHUNK)
            self.assertEqual((folder / "flash-1.bin").read_bytes(), reader.data)
            self.assertEqual((folder / "flash-2.bin").read_bytes(), reader.data)
            self.assertEqual(manifest["sha256"], hashlib.sha256(reader.data).hexdigest())
            self.assertEqual(json.loads((folder / "manifest.json").read_text()), manifest)
            self.assertEqual((folder / "flash-1.bin").stat().st_mode & 0o777, 0o600)

    def test_mismatch_uniform_or_truncated_read_never_creates_verified_manifest(self):
        for options in [dict(different=True), dict(uniform=True), dict(short=True)]:
            with tempfile.TemporaryDirectory() as name:
                folder = Path(name)
                with self.assertRaises(dump.BackupError):
                    dump.save_reads(FakeFlash(**options), folder, "URM Tour FX_007", 0xEF4013, lambda *a, **k: None)
                self.assertFalse((folder / "manifest.json").exists())

    def test_existing_backup_is_never_overwritten(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            (folder / "keep.txt").write_text("existing")
            reader = FakeFlash()
            with self.assertRaises(dump.BackupError):
                dump.save_reads(reader, folder, "URM Tour FX_007", 0xEF4013)
            self.assertEqual(reader.calls, 0)
            self.assertEqual((folder / "keep.txt").read_text(), "existing")

    def test_ota_or_unknown_identity_is_never_accepted_as_original(self):
        for identity in ["ota-URM Tour FX_007", "URM Tour FX_008", "", "FM-1_015"]:
            self.assertFalse(dump.supported_identity(identity))
        self.assertTrue(dump.supported_identity("URM Tour FX_007"))
        self.assertTrue(dump.supported_identity("Pocket AMP_105"))


if __name__ == "__main__":
    unittest.main()
