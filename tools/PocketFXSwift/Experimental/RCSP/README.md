# RCSP transfer tests

Run `bash Experimental/RCSP/test.sh` from the PocketFXSwift directory on macOS. Local and hosted tests compile the same [transfer core](../../Sources/PadRCSPTransfer.swift) as the application. The E5/E6 fixtures exercise device-driven transfer and session handling without a device write.

Supply any optional firmware fixtures independently. Keep them out of source control.
