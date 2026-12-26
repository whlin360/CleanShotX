// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CleanShotX",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "CleanShotX", targets: ["CleanShotX"])
    ],
    targets: [
        .executableTarget(
            name: "CleanShotX",
            path: "Sources/CleanShotX",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network")
            ]
        )
    ]
)
