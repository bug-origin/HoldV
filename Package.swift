// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HoldV",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "HoldVCore",
            targets: ["HoldVCore"]
        ),
        .executable(
            name: "HoldV",
            targets: ["HoldV"]
        )
    ],
    targets: [
        .target(
            name: "HoldVCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "HoldV",
            dependencies: ["HoldVCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Quartz"),
                .linkedFramework("PDFKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Vision"),
                .linkedFramework("VisionKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "HoldVCoreTests",
            dependencies: ["HoldVCore"]
        )
    ]
)
