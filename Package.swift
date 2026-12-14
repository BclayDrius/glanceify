// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Glanceify",
    platforms: [.macOS(.v26)],
    targets: [
        .target(
            name: "CBridge",
            path: "Sources/CBridge",
            cSettings: [.unsafeFlags(["-fobjc-arc"])]
        ),
        .executableTarget(
            name: "Glanceify",
            dependencies: ["CBridge"],
            path: "Sources/Glanceify",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
            ],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
            ]
        ),
        .testTarget(
            name: "GlanceifyTests",
            dependencies: ["Glanceify"],
            path: "Tests/GlanceifyTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        )
    ]
)
