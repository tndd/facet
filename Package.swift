// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Facet",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Facet", targets: ["Facet"]),
        .executable(name: "FacetTests", targets: ["FacetTests"])
    ],
    targets: [
        .target(
            name: "CMetrics",
            path: "Sources/CMetrics",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CMultitouch",
            path: "Sources/CMultitouch",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CTerminal",
            path: "Sources/CTerminal",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MonitorCore",
            dependencies: ["CMetrics"],
            path: "Sources/MonitorCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "AntiSleepCore",
            path: "Sources/AntiSleepCore"
        ),
        .target(
            name: "FacetCore",
            path: "Sources/FacetCore"
        ),
        .executableTarget(
            name: "Facet",
            dependencies: [
                "FacetCore",
                "MonitorCore",
                "AntiSleepCore",
                "CMultitouch",
                "CTerminal"
            ],
            path: "Sources/Facet",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Carbon"),
                .linkedFramework("Charts"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "FacetTests",
            dependencies: [
                "FacetCore",
                "MonitorCore",
                "AntiSleepCore",
                "CTerminal"
            ],
            path: "Sources/FacetTests"
        )
    ]
)
