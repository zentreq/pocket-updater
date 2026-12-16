# Tank Pro v040: stock-preserving WL83 ROM entry

**Status:** manufacturer-documented mechanism identified, but **not yet validated on the owner's Tank Pro PCB**. This is a hardware research runbook, not an instruction to bridge unidentified pins. Pocket Updater v0.3.46 macOS CI passed ([run 49795394187](https://github.com/zentreq/pocket-updater/actions/runs/49795394187)); its read-only NOR reader is still untested on the owner's hardware.

## Evidence

- [JieLi AC792N documentation §1.3, USB download](https://doc.zh-jieli.com/AC792/zh-cn/wifi_video_master/getting_started/preparation/update.html): on external-flash versions, MISO is temporarily grounded during power-on and released immediately; this enters USB download mode. The same page identifies the WL83 UBOOT1.00 USB device. This is a manufacturer-supported **boot-entry mechanism**, not a verified Tank Pro board-specific wiring diagram.
- [Tank Pro upstream ROM probe](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/BOOTSTATE2_PROBE.md): patched v038 firmware demonstrated WL83 ROM USB 4c4a:2942, SCSI INQUIRY WL83 / UBOOT1.00 / 1.00. The modification is **not** stock preserving and must not be used for an untouched stock v040 backup.
- [Upstream physical dump](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/FLASH_DUMP.md): the author's Pro had JEDEC EF 40 17 (Winbond 64 Mbit external SPI NOR) and a successful physical 0x800000-byte dump on macOS. The owner’s v040 photos instead show U2 GigaDevice GD25Q64ESIG; see the board-specific evidence below.
- [Winbond W25Q64JV datasheet index](https://www.winbond.com/hq/support/documentation/?__locale=en&category=%2F.categories%2Fresources%2Fdatasheet%2F&family=%2Fproduct%2Fcode-storage-flash%2Fqspi-nor%2Findex.html&line=%2Fproduct%2Fcode-storage-flash%2Findex.html&pno=W25Q64JVSSIQ): for the W25Q64JV SOIC-8 package, DO/IO1 (MISO) is pin 2 and GND is pin 4. **Only applicable if the actual part and package are confirmed**. Other chips, packages, markings or the separate looper NAND must not be assumed equivalent.
- [JieLi forced-upgrade tool 4.0 manual](https://doc.zh-jieli.com/Tools/zh-cn/dev_tools/forced_upgrade/index.html): external hardware can send a USB_KEY handshake at target reset. This is a second candidate for reaching ROM without editing firmware; Tank Pro compatibility, connector routing, battery-powered reset and handoff to macOS are not yet verified.

## Owner's v040 component identification (16 December 2026)

Owner-supplied macro photos identify:

| PCB reference | Marking | Identification |
|---|---|---|
| U1 | AC7925BE | JieLi AC7925B family DSP/SoC |
| U2 | 25Q64ESIG, GigaDevice | GD25Q64ESIG, SOP8 208mil, 64 Mbit (8 MiB) external SPI NOR; expected JEDEC C84017 |
| U15 | MKSV1GCL-AC | MK 1 Gbit (128 MiB main area) SPI NAND, WSON8; not the boot NOR |
| U16 and adjacent IC | 74HC595D | Shift registers, not flash |

Sources: [GD25Q64E manufacturer datasheet](https://download.gigadevice.com/Datasheet/DS-00484-GD25Q64E-Rev1.6.pdf) (pin table, JEDEC table and package ordering); [MK NAND part listing](https://www.lcsc.com/product-detail/C54820823.html). Actual live JEDEC and board revision are still unverified. In the U2 close-up with text upright and the pin-1 dot at bottom left, the bottom pins run **1, 2 (SO/IO1/MISO), 3 (WP#/IO2), 4 (VSS/GND)** left to right. The top pins run **8 (VCC), 7, 6, 5** left to right. Do not ground the NAND or VCC. This identifies the chip-level contacts, not a measured board test pad or electrically validated fixture. Confirm ground and power/reset behavior before an experienced technician attempts the documented entry method. The photos are not published here.

Pocket Updater v0.3.47 adds the datasheet-supported C84017 NOR to its exact-ID read-only allowlist and records the detected ID rather than a hard-coded Winbond value. The existing Winbond path remains accepted. GigaDevice hardware behavior and stock-preserving ROM entry are still untested; no NAND backup is implemented.

## Why this may preserve the stock image

The MISO method temporarily prevents a valid flash boot; it is not an erase, program or firmware upgrade command. It avoids deliberate modification of stock v040. Electrical misuse can still damage hardware. Do not equate "no firmware programming" with guaranteed safety or confirmed preservation of every runtime/user-data byte. The new physical backup compares the captured primary image with the exact archived v040 package.

Normal USB mode (3654:7756) and A+B tank_recovery are not ROM mode. Upstream found the stock recovery updater can stall. The stock 0x24 command was a NACK on the upstream device; the ROM trigger requires a firmware patch. Do not use any Tank G/B/WL82 ROM operations or purposely corrupt flash, interrupt firmware update, or attempt arbitrary button combinations that may reset settings.

## Required board confirmation before any electrical action

1. Close other MIDI tools. With the device in normal mode, record identity and capture user data using Pocket Updater (quick or full user storage).
2. Power the pedal off, disconnect USB and power, and obtain sharp photos of the main/control and I/O boards, readable PCB revision and the full markings of memory chips near the SoC. The battery may remain electrically connected despite the power switch. Do not remove shields, pry on or short the battery, or work on a powered PCB to identify pins.
3. Identify the **external boot NOR**, not other 8-pin analogue/logic ICs, RAM or looper NAND. Obtain its exact manufacturer/package pinout; locate actual pin 1, ground and the MISO signal/test pad. Verify with a qualified electronics technician if any uncertainty remains.
4. Only after board-specific confirmation should an experienced technician implement the manufacturer's temporary MISO-low-at-reset procedure using a controlled, appropriate fixture. The official page calls for grounding MISO then releasing it immediately after power-on; do not make a permanent short, bridge random pins, attach a programmer's power supply, or introduce a 5 V signal. A driven SPI data line can create contention; no universal resistor/contact geometry is specified. Stop if the unit does not behave as expected, the package is inaccessible, power cannot be controlled, or the contacts cannot be confidently identified.

This project does not designate a solder point or prescribe a direct hard short for any uninspected Tank Pro revision.

## Read-only USB acceptance and reset

Connect only the target pedal to macOS. Before any backup helper, use USB enumeration (no flash access):

    system_profiler SPUSBDataType
    ioreg -p IOUSB -w0 -l

Expected candidate success:

| Field | Value |
|---|---|
| Vendor ID | 0x4c4a |
| Product ID | 0x2942 |
| USB product | WL83UBOOT1.00 (display spacing may differ) |
| Interface | Mass-storage / SCSI / bulk-only |
| INQUIRY (checked by helper) | WL83 / UBOOT1.00 / 1.00 |

Ignore any macOS disk-initialization prompt. Do not mount, initialize, format or run an updater. If USB still shows 3654:7756 / TANK PRO, it is not ROM. If nothing enumerates, stop, remove the temporary connection and return power to its ordinary state. Do not experiment with other pins. A normal cold boot must be recoverable.

First verify that ROM enumeration is repeatable and normal boot returns to TANK PRO_040 when the temporary connection is removed and the pedal is power-cycled. Record the board revision and USB descriptors privately. This is the remaining hardware validation gate. Nothing about the manufacturer's boot entry method authenticates the specific unit.

## Full physical NOR dump

Once the temporary connection has been released and the pedal has independently entered exact WL83 ROM:

1. Open Pocket Updater v0.3.47 or newer > Backups > Tank Pro > Back Up Physical NOR.
2. Select the reviewed vendor wl83loader.bin and the exact stock v040 FWSC (SHA-256 pins in the README). The stock file supplies only the verified configuration; it is not flashed.
3. Authorize the read-only macOS helper. It checks the ROM signature and exact EF4017 (Winbond) or C84017 (GigaDevice) NOR before reading; it verifies the seven RAM-loader safety patches and all uploaded blocks. It reads two complete 8,388,608-byte copies.
4. Accept only equal full copies with manifest and SHA-256, compiled config match and no UNVERIFIED marker. Check stock-primary match, and verify normal v040 boot and user-data backups afterward. If the stock-primary comparison differs, retain the dump as evidence but do not claim a byte-exact stock code region.
5. Keep two private offline backups. No restoration operation or looper NAND extraction is implemented.

If access to the board is impractical, investigate the manufacturer's USB_KEY tool instead; no Windows updater is required merely to observe USB enumeration on macOS. Do not buy/use an unverified adapter or claim ROM entry from a normal MIDI message. A successful target-side reset handshake and exact WL83 enumeration must be established before using Pocket Updater.
