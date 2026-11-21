// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Roche",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Roche", targets: ["Roche"]),
        .executable(name: "rochectl", targets: ["rochectl"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2")
    ],
    targets: [
        .target(
            name: "RocheCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(name: "Roche", dependencies: ["RocheCore"]),
        .executableTarget(
            name: "rochectl",
            dependencies: [
                "RocheCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "RocheCoreTests",
            dependencies: ["RocheCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
