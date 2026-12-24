// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterRunRecorder",
    platforms: [.macOS(.v14), .iOS(.v26)],
    products: [
        .library(name: "RecorderCore", targets: ["RecorderCore"]),
        .library(name: "SQLiteRecordingStore", targets: ["SQLiteRecordingStore"]),
        .library(name: "RunSync", targets: ["RunSync"]),
        .library(name: "Atproto", targets: ["Atproto"]),
        .library(name: "RunSpace", targets: ["RunSpace"]),
        .library(name: "TrackFiles", targets: ["TrackFiles"]),
        .executable(name: "recorder-probe", targets: ["RecorderProbe"]),
        .executable(name: "run-import", targets: ["RunImport"]),
        .executable(name: "run-space-probe", targets: ["RunSpaceProbe"])
    ],
    dependencies: [
        .package(url: "https://github.com/garmin/fit-swift-sdk.git", exact: "21.223.0")
    ],
    targets: [
        .target(name: "RecorderCore"),
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "SQLiteRecordingStore", dependencies: ["RecorderCore", "CSQLite"]),
        .target(name: "RunSync", dependencies: ["RecorderCore", "CSQLite"]),
        .testTarget(name: "RunSyncTests", dependencies: ["RunSync", "RecorderCore", "SQLiteRecordingStore", "CSQLite"], exclude: ["Fixtures"]),
        .target(name: "Atproto"),
        .target(name: "TrackFiles", dependencies: ["RecorderCore", .product(name: "FITSwiftSDK", package: "fit-swift-sdk")]),
        .testTarget(name: "TrackFilesTests", dependencies: ["TrackFiles", "RecorderCore"]),
        .target(name: "RunSpace", dependencies: ["Atproto", "RecorderCore", "TrackFiles"]),
        .testTarget(name: "RunSpaceTests", dependencies: ["RunSpace", "Atproto", "RecorderCore", "SQLiteRecordingStore", "TrackFiles"]),
        .executableTarget(name: "RunSpaceProbe", dependencies: ["RunSpace", "Atproto", "RecorderCore"]),
        .executableTarget(name: "RecorderProbe", dependencies: ["RecorderCore", "SQLiteRecordingStore"]),
        .executableTarget(name: "RunImport", dependencies: ["RunSync"]),
        .testTarget(name: "RecorderTests", dependencies: ["RecorderCore", "SQLiteRecordingStore", "CSQLite"])
    ]
)
