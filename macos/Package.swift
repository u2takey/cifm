// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CiFm",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "CiFmCore",
            targets: ["CiFmCore"]
        ),
        .executable(
            name: "CiFm",
            targets: ["CiFm"]
        )
    ],
    targets: [
        .target(
            name: "CiFmCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("MediaPlayer")
            ]
        ),
        .executableTarget(
            name: "CiFm",
            dependencies: ["CiFmCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "CiFmCoreTests",
            dependencies: ["CiFmCore"]
        )
    ]
)
