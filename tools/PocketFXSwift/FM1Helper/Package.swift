// swift-tools-version: 6.1
import PackageDescription

// Pinned FM1Kit is fetched and verified by build_fm1_helper.sh before SwiftPM runs.
let package = Package(
    name: "PocketFM1Backup",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "FM1Kit", path: "../build/FM1Kit")],
    targets: [.executableTarget(name: "PocketFM1Backup",
        dependencies: [.product(name: "FM1Rescue", package: "FM1Kit"),
                       .product(name: "FM1Kit", package: "FM1Kit")]),
        .executableTarget(name: "PocketFM1Restore", dependencies:[.product(name:"FM1Kit",package:"FM1Kit")])],
    swiftLanguageModes: [.v5]
)
