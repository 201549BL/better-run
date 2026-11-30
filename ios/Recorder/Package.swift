// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterRunRecorder",
    platforms: [.macOS(.v14), .iOS(.v26)],
    products: [
        .library(name: "RecorderCore", targets: ["RecorderCore"]),
        .library(name: "SQLiteRecordingStore", targets: ["SQLiteRecordingStore"]),
        .library(name: "RunSync", targets: ["RunSync"]),
        .executable(name: "recorder-probe", targets: ["RecorderProbe"]),
        .executable(name: "run-import", targets: ["RunImport"])
    ],
    targets: [
        .target(name: "RecorderCore"),
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "SQLiteRecordingStore", dependencies: ["RecorderCore", "CSQLite"]),
        .target(name: "RunSync", dependencies: ["RecorderCore", "CSQLite"]),
        .testTarget(name: "RunSyncTests", dependencies: ["RunSync", "RecorderCore", "SQLiteRecordingStore", "CSQLite"], exclude: ["Fixtures"]),
        .executableTarget(name: "RecorderProbe", dependencies: ["RecorderCore", "SQLiteRecordingStore"]),
        .executableTarget(name: "RunImport", dependencies: ["RunSync"]),
        .testTarget(name: "RecorderTests", dependencies: ["RecorderCore", "SQLiteRecordingStore", "CSQLite"])
    ]
)
