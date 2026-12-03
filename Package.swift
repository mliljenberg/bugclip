// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BugClip",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "BugClip", targets: ["BugClip"])
    ],
    targets: [
        .executableTarget(
            name: "BugClip",
            path: "Sources/BugClip",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
