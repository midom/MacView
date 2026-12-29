// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacView",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacView", targets: ["MacView"]),
        .executable(name: "MacViewPMUHelper", targets: ["MacViewPMUHelper"]),
    ],
    targets: [
        .target(
            name: "CMacViewBridge",
            path: "Sources/CMacViewBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-fobjc-arc"])
            ],
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "MacViewPMUHelper",
            dependencies: ["CMacViewBridge"],
            path: "Sources/MacViewPMUHelper",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "MacView",
            dependencies: ["CMacViewBridge"],
            path: "Sources/MacView",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("IOKit"),
            ]
        ),
        .testTarget(
            name: "MacViewTests",
            dependencies: ["CMacViewBridge"],
            path: "Tests/MacViewTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
