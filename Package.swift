// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Winderstat",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Winderstat",
            path: "Sources/Winderstat",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WinderstatTests",
            dependencies: ["Winderstat"],
            path: "Tests/WinderstatTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
