// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lintel",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Lintel",
            path: "Sources/Lintel",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
