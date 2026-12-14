// swift-tools-version: 6.0
import Foundation
import PackageDescription

let libDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Artifacts/lib")
    .path

let package = Package(
    name: "Barwise",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "BarwiseKit", targets: ["BarwiseKit"]),
        .executable(name: "Barwise", targets: ["Barwise"]),
        .executable(name: "FakeItems", targets: ["FakeItems"])
    ],
    targets: [
        .target(
            name: "CBarwiseCoreFFI",
            path: "Sources/CBarwiseCoreFFI",
            publicHeadersPath: "."
        ),
        .target(
            name: "BarwiseCoreBindings",
            dependencies: [
                .target(name: "CBarwiseCoreFFI")
            ],
            path: "Sources/BarwiseCoreBindings",
            linkerSettings: [
                .unsafeFlags(["-L", libDir, "-lbarwise_core"])
            ]
        ),
        .target(
            name: "BarwiseKit",
            dependencies: [
                .target(name: "BarwiseCoreBindings")
            ],
            path: "Sources/BarwiseKit"
        ),
        .executableTarget(
            name: "Barwise",
            dependencies: [
                .target(name: "BarwiseKit")
            ],
            path: "Sources/Barwise"
        ),
        .executableTarget(
            name: "FakeItems",
            path: "Sources/FakeItems"
        ),
        .testTarget(
            name: "BarwiseTests",
            dependencies: [
                .target(name: "BarwiseKit")
            ],
            path: "Tests/BarwiseTests"
        )
    ]
)
