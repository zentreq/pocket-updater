#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Protocol adapted from kagaimiq/jl-uboot-tool (MIT); see bundled licence.
# Read-only flash procedure follows hugelton/Pendel tools/pa_uboot_dump.py.
"""Two independent original-flash reads. No flash-write or erase commands."""
import argparse
import hashlib
import json
import os
import platform
from pathlib import Path
import re
import struct
import sys
import time

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "Python"))
VID, PID = 0x4C4A, 0x8057
READER_BLOB = "3b47cffaf7bd87f27163ca7bf0c7deb0c783ac87"
READER_SIZE = 24064
RAM = 0x1C02000
CHUNK = 512
VERSION = "0.3.3"
# M-Flasher waits for macOS to offer the interface again after device capture.
# Reference: jvitkauskas/m-flasher, 41a9767d3eeb, src/usb.rs (MIT).
CLAIM_RETRIES = 30
CLAIM_RETRY_INTERVAL = 0.1


class BackupError(Exception):
    pass


class USBAccessError(BackupError):
    def __init__(self, stage, error, interface=None):
        self.details = dict(stage=stage, exception=type(error).__name__, message=str(error),
                            errno=getattr(error, "errno", None),
                            backend_error_code=getattr(error, "backend_error_code", None),
                            interface=interface, platform=platform.platform(), vid="4c4a", pid="8057",
                            helper_version=VERSION, effective_uid=os.geteuid())
        codes = ", ".join("%s=%s" % (key, self.details[key]) for key in ("errno", "backend_error_code") if self.details[key] is not None)
        super().__init__("USB backup stopped at %s: %s%s. No flash write was issued. See Diagnostics → Copy Log." % (stage, error, " (" + codes + ")" if codes else ""))


def save_diagnostic(directory, details):
    try:
        with (Path(directory) / "usb-diagnostic.json").open("x") as stream:
            os.chmod(Path(directory) / "usb-diagnostic.json", 0o600)
            if os.geteuid() == 0:
                owner = Path(directory).stat()
                os.chown(Path(directory) / "usb-diagnostic.json", owner.st_uid, owner.st_gid)
            json.dump(details, stream, indent=2)
    except OSError:
        pass  # The event log remains available; never overwrite another diagnostic.


def emit(event, **fields):
    print(json.dumps(dict(event=event, **fields)), flush=True)


def crc16(data):
    value = 0
    for byte in data:
        value ^= byte << 8
        for _ in range(8):
            value = ((value << 1) ^ (0x1021 if value & 0x8000 else 0)) & 0xFFFF
    return value


def git_blob(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()


def read_reader():
    blob = (ROOT / "wl82loader.bin").read_bytes()
    if len(blob) != READER_SIZE or git_blob(blob) != READER_BLOB:
        raise BackupError("The bundled RAM reader failed its integrity check. Reinstall this app.")
    return blob


def supported_identity(identity):
    return identity == "URM Tour FX_007" or re.fullmatch(r"Pocket AMP_[0-9]{3}", identity) is not None


def cdb(command, args=b""):
    raw = struct.pack(">H", command) + args
    if len(raw) > 16:
        raise BackupError("Invalid backup command length.")
    return raw.ljust(16, b"\xff")


def check_command(command, size, outgoing, flash_size):
    """Reject every command outside the narrow flash-backup procedure."""
    if command == b"\x12\0\0\0\x24\0" and size == 36 and not outgoing:
        return
    if len(command) != 16:
        raise BackupError("Command is not part of the backup protocol.")
    opcode = int.from_bytes(command[:2], "big")
    if opcode == 0xFB06 and outgoing:
        address = int.from_bytes(command[2:6], "big")
        length = int.from_bytes(command[6:8], "big")
        if RAM <= address and address + length <= RAM + READER_SIZE and size == length and 0 < size <= CHUNK:
            return
    elif opcode == 0xFB08 and not outgoing and size == 16:
        if command == cdb(0xFB08, struct.pack(">IH", RAM, 1)):
            return
    elif opcode in (0xFC09, 0xFC0A) and not outgoing and size == 16:
        expected = cdb(opcode, struct.pack(">I", 0xAC6900) if opcode == 0xFC09 else b"")
        if command == expected:
            return
    elif opcode == 0xFD05 and not outgoing:
        address = int.from_bytes(command[2:6], "big")
        length = int.from_bytes(command[6:8], "big")
        if 0 < size <= CHUNK and size == length and 0 <= address and address + size <= flash_size:
            return
    raise BackupError("Blocked a command outside the read-only flash-backup procedure.")


def make_cbw(tag, command, size, outgoing):
    if not 0 < len(command) <= 16 or not 0 <= size <= CHUNK:
        raise BackupError("Invalid USB backup request.")
    return struct.pack("<IIIBBB", 0x43425355, tag, size, 0 if outgoing else 0x80, 0, len(command)) + command.ljust(16, b"\0")


def check_csw(raw, tag):
    if len(raw) != 13:
        raise BackupError("Short USB command status.")
    signature, got_tag, residue, status = struct.unpack("<IIIB", raw)
    if signature != 0x53425355 or got_tag != tag or residue != 0 or status != 0:
        raise BackupError("USB command status did not confirm a complete transfer.")


class BulkOnly:
    def __init__(self, device, endpoint_in, endpoint_out):
        self.device, self.endpoint_in, self.endpoint_out = device, endpoint_in, endpoint_out
        self.tag, self.flash_size = 0, 0

    def transfer(self, command, size, outgoing=None):
        is_out = outgoing is not None
        check_command(command, size, is_out, self.flash_size)
        if is_out and len(outgoing) != size:
            raise BackupError("Invalid RAM reader chunk.")
        self.tag = self.tag % 0xFFFFFFFF + 1
        wrapper = make_cbw(self.tag, command, size, is_out)
        if self.device.write(self.endpoint_out, wrapper, timeout=5000) != len(wrapper):
            raise BackupError("Short USB command write.")
        if is_out:
            if self.device.write(self.endpoint_out, outgoing, timeout=5000) != size:
                raise BackupError("Short RAM reader write.")
            result = b""
        else:
            result = bytes(self.device.read(self.endpoint_in, size, timeout=5000))
            if len(result) != size:
                raise BackupError("Short USB data read; incomplete data will not be accepted as a backup.")
        check_csw(bytes(self.device.read(self.endpoint_in, 13, timeout=5000)), self.tag)
        return result

    def response(self, opcode, args=b""):
        data = self.transfer(cdb(opcode, args), 16)
        if data[:2] != struct.pack(">H", opcode):
            raise BackupError("The RAM reader returned an unexpected command response.")
        return data[2:]

    def start_reader(self, blob):
        if len(blob) != READER_SIZE or git_blob(blob) != READER_BLOB:
            raise BackupError("RAM reader integrity check failed before device access.")
        inquiry = self.transfer(b"\x12\0\0\0\x24\0", 36)
        if inquiry[16:32].decode("ascii", errors="replace").strip() != "UBOOT1.00":
            raise BackupError("USB device is not the expected UBOOT1.00 ROM loader.")
        for offset in range(0, len(blob), CHUNK):
            data = blob[offset:offset + CHUNK]
            args = struct.pack(">IH", RAM + offset, len(data)) + b"\0" + struct.pack("<H", crc16(data))
            self.transfer(cdb(0xFB06, args), len(data), data)
        self.response(0xFB08, struct.pack(">IH", RAM, 1))
        # A read-key query unlocks flash reads on loaders requiring it. Its value is not saved or changed.
        self.response(0xFC09, struct.pack(">I", 0xAC6900))
        info = self.response(0xFC0A)
        kind, flash_id = info[0], int.from_bytes(info[2:6], "little")
        capacity = flash_id & 255
        if kind not in (0x03, 0x16) or not 0x13 <= capacity <= 0x18:
            raise BackupError("Unsupported flash type or capacity; no flash read was started.")
        self.flash_size = 1 << capacity
        return flash_id

    def read_flash(self, address, count):
        return self.transfer(cdb(0xFD05, struct.pack(">IH", address, count)), count)


def backend():
    try:
        import usb.core
        import usb.backend.libusb1
        library = ROOT / "libusb-1.0.dylib"
        if not library.is_file():
            raise BackupError("USB support is missing from this app bundle.")
        result = usb.backend.libusb1.get_backend(find_library=lambda _: str(library))
        if result is None:
            raise BackupError("The bundled USB library could not be loaded.")
        return result
    except ImportError as error:
        raise BackupError("Bundled Python USB support is missing. Reinstall the app.") from error


def rom_devices(usb_backend):
    import usb.core
    return list(usb.core.find(find_all=True, idVendor=VID, idProduct=PID, backend=usb_backend))


class USBSession:
    def __init__(self, usb_backend, capture_rom=False):
        self.backend, self.device, self.interface = usb_backend, None, None
        self.capture_rom, self.captured_interface = capture_rom, None
        self.access_details = dict(capture_requested=capture_rom,
                                   capture_result="not_attempted" if capture_rom else "not_requested",
                                   claim_attempts=0, claim_retry_limit=CLAIM_RETRIES,
                                   claim_retry_interval_ms=int(CLAIM_RETRY_INTERVAL * 1000))

    def __enter__(self):
        import usb.core
        import usb.util
        deadline = time.monotonic() + 30
        while True:
            devices = rom_devices(self.backend)
            if len(devices) > 1:
                raise BackupError("More than one ROM device appeared; backup stopped.")
            if devices:
                self.device = devices[0]
                break
            if time.monotonic() >= deadline:
                raise BackupError("The pedal did not enter USB ROM mode. No flash was written; reconnect and identify it again.")
            time.sleep(0.2)
        stage, number = "read active USB configuration", None
        try:
            config = self.device.get_active_configuration()
            stage = "inspect mass-storage interface"
            candidates = []
            for interface in config:
                if (interface.bInterfaceClass, interface.bInterfaceSubClass, interface.bInterfaceProtocol, interface.bAlternateSetting) != (8, 6, 0x50, 0):
                    continue
                bulk = [e for e in interface if usb.util.endpoint_type(e.bmAttributes) == usb.util.ENDPOINT_TYPE_BULK]
                incoming = [e for e in bulk if usb.util.endpoint_direction(e.bEndpointAddress) == usb.util.ENDPOINT_IN]
                outgoing = [e for e in bulk if usb.util.endpoint_direction(e.bEndpointAddress) == usb.util.ENDPOINT_OUT]
                if len(incoming) == len(outgoing) == 1:
                    candidates.append((interface.bInterfaceNumber, incoming[0].bEndpointAddress, outgoing[0].bEndpointAddress))
            if len(candidates) != 1:
                raise BackupError("Expected exactly one USB mass-storage bulk-only interface.")
            number, incoming, outgoing = candidates[0]
            if self.capture_rom:
                if sys.platform != "darwin" or os.geteuid() != 0:
                    raise BackupError("USB ROM capture requires explicitly authorized administrator access on macOS.")
                if self.device.idVendor != VID or self.device.idProduct != PID:
                    raise BackupError("Refused capture: device is not the selected JieLi ROM device.")
            stage = "claim USB interface"
            self.access_details["claim_attempts"] = 1
            try:
                usb.util.claim_interface(self.device, number)
            except usb.core.USBError as initial_error:
                if not self.capture_rom:
                    raise
                self.access_details["initial_claim_error"] = dict(
                    message=str(initial_error), errno=getattr(initial_error, "errno", None),
                    backend_error_code=getattr(initial_error, "backend_error_code", None))
                emit("diagnostic", details=dict(stage=stage, helper_version=VERSION,
                     effective_uid=os.geteuid(), interface=number, **self.access_details))
                stage = "capture ROM device from macOS driver"
                self.access_details["capture_result"] = "failed"
                # Do not rely on is_kernel_driver_active: libusb on macOS can
                # report no driver while the disk driver still owns the device.
                self.device.detach_kernel_driver(number)
                self.captured_interface = number
                self.access_details["capture_result"] = "succeeded"
                emit("diagnostic", details=dict(stage=stage, helper_version=VERSION,
                     effective_uid=os.geteuid(), interface=number, **self.access_details))
                stage = "claim USB interface"
                last_error = initial_error
                for _ in range(CLAIM_RETRIES):
                    time.sleep(CLAIM_RETRY_INTERVAL)
                    self.access_details["claim_attempts"] += 1
                    try:
                        usb.util.claim_interface(self.device, number)
                    except usb.core.USBError as error:
                        last_error = error
                    else:
                        break
                else:
                    raise last_error
            self.interface = number
            if self.capture_rom and self.captured_interface is None:
                self.access_details["capture_result"] = "not_needed"
            emit("diagnostic", details=dict(stage=stage, message="USB interface claimed",
                 helper_version=VERSION, effective_uid=os.geteuid(), interface=number,
                 **self.access_details))
            return BulkOnly(self.device, incoming, outgoing)
        except Exception as error:
            cleanup_error = None
            try:
                self.__exit__(None, None, None)
            except Exception as cleanup:
                cleanup_error = str(cleanup)
            if isinstance(error, BackupError):
                raise
            failure = USBAccessError(stage, error, number)
            failure.details.update(self.access_details)
            if self.capture_rom and sys.platform == "darwin" and stage == "claim USB interface":
                failure.args = (str(failure) + " If macOS asks for removable-volume access, choose Allow. If access was previously denied, check System Settings → Privacy & Security → Files & Folders. Start the app in your logged-in desktop session.",)
            if cleanup_error:
                failure.details["cleanup_error"] = cleanup_error
            raise failure from error

    def __exit__(self, *_):
        import usb.util
        if self.device is not None:
            try:
                if self.interface is not None:
                    usb.util.release_interface(self.device, self.interface)
            finally:
                try:
                    if self.captured_interface is not None:
                        try:
                            self.device.attach_kernel_driver(self.captured_interface)
                        except Exception as error:
                            emit("diagnostic", details=dict(stage="release ROM device capture", message=str(error), next_step="Power-cycle the pedal after the backup has stopped."))
                finally:
                    usb.util.dispose_resources(self.device)


def save_reads(reader, directory, identity, flash_id, progress=emit):
    if not supported_identity(identity):
        raise BackupError("Unsupported original firmware identity.")
    size = reader.flash_size
    if size < 1 << 19 or size > 1 << 24 or size & (size - 1):
        raise BackupError("Unsupported flash size.")
    directory = Path(directory)
    if not directory.is_dir() or directory.is_symlink() or any(directory.iterdir()):
        raise BackupError("Choose a new, empty backup folder. Existing backups will not be overwritten.")
    hashes = []
    for pass_number in (1, 2):
        target = directory / ("flash-%d.bin" % pass_number)
        partial = directory / ("flash-%d.partial" % pass_number)
        digest, distinct = hashlib.sha256(), set()
        with partial.open("xb") as stream:
            os.chmod(partial, 0o600)
            if os.geteuid() == 0:
                owner = directory.stat()
                os.chown(partial, owner.st_uid, owner.st_gid)
            for address in range(0, size, CHUNK):
                if time.monotonic() > getattr(reader, "deadline", float("inf")):
                    raise BackupError("Backup exceeded its time limit; incomplete files are not verified backups.")
                data = reader.read_flash(address, min(CHUNK, size - address))
                if len(data) != min(CHUNK, size - address):
                    raise BackupError("Incomplete flash read.")
                stream.write(data)
                digest.update(data)
                distinct.update(data)
                if address % 32768 == 0 or address + len(data) == size:
                    progress("progress", pass_number=pass_number, fraction=((pass_number - 1) * size + address + len(data)) / (2 * size), message="Reading original flash: pass %d of 2" % pass_number)
            stream.flush()
            os.fsync(stream.fileno())
        if len(distinct) < 2:
            raise BackupError("The flash read is uniform; it will not be accepted as a backup.")
        partial.rename(target)
        hashes.append(digest.hexdigest())
    if hashes[0] != hashes[1]:
        raise BackupError("The two flash reads differ. Keep these files for diagnosis; this is not a verified backup.")
    manifest = dict(schema=1, kind="pocketfx-original-flash", original_identity=identity,
                    flash_size=size, sha256=hashes[0], files=["flash-1.bin", "flash-2.bin"],
                    loader_git_blob=READER_BLOB, flash_id="%08x" % flash_id,
                    created_utc=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), reads_match=True)
    with (directory / "manifest.json").open("x") as stream:
        os.chmod(directory / "manifest.json", 0o600)
        if os.geteuid() == 0:
            owner = directory.stat()
            os.chown(directory / "manifest.json", owner.st_uid, owner.st_gid)
        json.dump(manifest, stream, indent=2)
        stream.flush()
        os.fsync(stream.fileno())
    progress("complete", folder=str(directory), sha256=hashes[0], flash_size=size)
    return manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check-runtime", action="store_true")
    mode.add_argument("--preflight", action="store_true")
    mode.add_argument("--diagnose", action="store_true")
    mode.add_argument("--dump", action="store_true")
    parser.add_argument("--output")
    parser.add_argument("--identity")
    parser.add_argument("--capture-rom", action="store_true", help="Explicit administrator-authorized capture of the single ROM device; dump mode only")
    args = parser.parse_args(argv)
    if args.capture_rom and (not args.dump or sys.platform != "darwin" or os.geteuid() != 0):
        raise BackupError("ROM capture is allowed only for a macOS administrator-authorized backup.")
    deadline = time.monotonic() + 600
    if sys.version_info < (3, 9):
        raise BackupError("Python 3.9 or later is required. Install Apple's Command Line Tools or Python 3.")
    blob = read_reader()
    usb_backend = backend()
    if args.diagnose:
        devices = rom_devices(usb_backend)
        report = dict(platform=platform.platform(), python=sys.version.split()[0], rom_devices=len(devices), devices=[])
        for device in devices:
            item = dict(vid="4c4a", pid="8057", interfaces=[])
            try:
                for interface in device.get_active_configuration():
                    entry = dict(number=int(interface.bInterfaceNumber), alternate=int(interface.bAlternateSetting),
                                 device_class=int(interface.bInterfaceClass), subclass=int(interface.bInterfaceSubClass), protocol=int(interface.bInterfaceProtocol))
                    try:
                        entry["kernel_driver_active"] = bool(device.is_kernel_driver_active(interface.bInterfaceNumber))
                    except Exception as error:
                        entry["driver_query"] = str(error)
                    item["interfaces"].append(entry)
            except Exception as error:
                item["access_error"] = USBAccessError("read active USB configuration", error).details
            finally:
                import usb.util
                try:
                    usb.util.dispose_resources(device)
                except Exception as error:
                    item["cleanup_error"] = str(error)
            report["devices"].append(item)
        emit("diagnostic", details=report)
        emit("ready", diagnostic_only=True)
    elif args.check_runtime:
        emit("ready", bundled_usb=True)
    elif args.preflight:
        if rom_devices(usb_backend):
            raise BackupError("A USB ROM device is already connected. Reconnect the original pedal normally, disconnect other JieLi devices and identify it again.")
        emit("ready", rom_devices=0)
    else:
        if not args.output or not args.identity or not supported_identity(args.identity):
            raise BackupError("A destination and supported original identity are required.")
        emit("diagnostic", details=dict(stage="start original firmware backup", helper_version=VERSION,
             effective_uid=os.geteuid(), capture_requested=args.capture_rom,
             action="administrator-backup" if args.capture_rom else "standard-backup"))
        emit("progress", fraction=0, message="Waiting for USB ROM mode")
        try:
            with USBSession(usb_backend, capture_rom=args.capture_rom) as reader:
                reader.deadline = deadline
                flash_id = reader.start_reader(blob)
                save_reads(reader, args.output, args.identity, flash_id)
        except USBAccessError as error:
            save_diagnostic(args.output, error.details)
            emit("diagnostic", details=error.details)
            raise
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        emit("error", message=str(error))
        sys.exit(1)
