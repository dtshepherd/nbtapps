// swift-tools-version: 5.9
// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import PackageDescription

let package = Package(
    name: "NBTLink",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NBTLink", targets: ["NBTLink"]),
        .executable(name: "nbtprobe", targets: ["nbtprobe"]),
    ],
    targets: [
        .target(name: "NBTLink"),
        .executableTarget(name: "nbtprobe", dependencies: ["NBTLink"]),
        .testTarget(name: "NBTLinkTests", dependencies: ["NBTLink"]),
    ]
)
