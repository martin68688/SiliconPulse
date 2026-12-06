// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SiliconPulse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SiliconPulse", targets: ["SiliconPulse"])
    ],
    targets: [
        .executableTarget(
            name: "SiliconPulse",
            path: "Sources/SiliconPulse",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
