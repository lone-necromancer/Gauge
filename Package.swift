// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "Gauge",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "CLibproc", path: "Sources/CLibproc"),
        .executableTarget(
            name: "Gauge",
            dependencies: ["CLibproc"],
            path: "Sources/Gauge",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("AppKit")]
        ),
        .testTarget(
            name: "GaugeTests",
            dependencies: ["Gauge"],
            path: "Tests/GaugeTests"
        )
    ]
)
