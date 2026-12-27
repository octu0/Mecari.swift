// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mecari.swift",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "Mecari",
            targets: ["Mecari"]
        ),
        .executable(
            name: "mecari-cli",
            targets: ["MecariCLI"]
        ),
        .plugin(
            name: "DownloadMecariModels",
            targets: ["DownloadMecariModels"]
        )
    ],
    targets: [
        .target(
            name: "Mecari",
            path: "Sources/Mecari"
        ),
        .executableTarget(
            name: "MecariCLI",
            dependencies: ["Mecari"],
            path: "Sources/MecariCLI"
        ),
        .plugin(
            name: "DownloadMecariModels",
            capability: .command(
                intent: .custom(
                    verb: "download-mecari-models",
                    description: "Download and verify pre-trained Mecari models for a release tag."
                ),
                permissions: [
                    .allowNetworkConnections(
                        scope: .all(ports: [443]),
                        reason: "Download pre-trained Mecari model files and SHA256SUMS.txt from GitHub Releases."
                    ),
                    .writeToPackageDirectory(
                        reason: "Save verified Mecari model files into the requested directory."
                    )
                ]
            ),
            dependencies: ["MecariCLI"],
            path: "Plugins/DownloadMecariModels"
        ),
        .testTarget(
            name: "MecariTests",
            dependencies: ["Mecari"],
            path: "Tests/MecariTests"
        ),
        .testTarget(
            name: "MecariCLITests",
            dependencies: ["MecariCLI", "Mecari"],
            path: "Tests/MecariCLITests"
        )
    ]
)
