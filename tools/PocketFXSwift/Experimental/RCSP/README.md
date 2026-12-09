# Historical RCSP transfer core

Reference and regression fixtures for the device-driven RCSP E5/E6 transfer engine. The current native transport and session sources are in Sources. From the PocketFXSwift directory: `swiftc -swift-version 5 -O Experimental/RCSP/PadRCSPTransfer.swift Experimental/OTA/BluetoothOTAProtocol.swift Experimental/RCSP/Tests/main.swift -o /tmp/pad-rcsp-test && /tmp/pad-rcsp-test`. Optional firmware fixtures must be obtained independently; no private firmware is included. The test does not write a physical device.
