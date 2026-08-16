// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SnapMate",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "SnapMate",
            path: "Sources/SnapMate"
        )
    ]
)
