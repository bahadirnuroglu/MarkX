// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BookmarkX",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "BookmarkX",
            path: "Sources/BookmarkX",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
