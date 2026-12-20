#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
xcrun swiftc -swift-version 5 -O \
  Sources/PadRCSPTransfer.swift Sources/BluetoothOTAProtocol.swift \
  Sources/JieliHashPair.swift Sources/PadWriteAdmission.swift \
  Sources/RCSPInstallSession.swift Experimental/RCSP/Tests/main.swift \
  -o build/rcsp-tests
./build/rcsp-tests
