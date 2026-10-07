// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BackupMonitor",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "BackupMonitor",
            path: "Sources/BackupMonitor"
        )
    ]
)
