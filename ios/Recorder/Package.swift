// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterRunRecorder",
    platforms: [.macOS(.v14), .iOS(.v26)],
    products: [
        .library(name: "RecorderCore", targets: ["RecorderCore"]),
        .library(name: "SQLiteRecordingStore", targets: ["SQLiteRecordingStore"]),
        .library(name: "Atproto", targets: ["Atproto"]),
        .library(name: "RunSpace", targets: ["RunSpace"]),
        .library(name: "TrackFiles", targets: ["TrackFiles"]),
        .library(name: "RuneContract", targets: ["RuneContract"]),
        .executable(name: "recorder-probe", targets: ["RecorderProbe"]),
        .executable(name: "run-space-probe", targets: ["RunSpaceProbe"])
    ],
    dependencies: [
        .package(url: "https://github.com/garmin/fit-swift-sdk.git", exact: "21.223.0")
    ],
    targets: [
        .target(name: "RecorderCore"),
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "SQLiteRecordingStore", dependencies: ["RecorderCore", "CSQLite"]),
        .target(name: "Atproto"),
        .target(name: "TrackFiles", dependencies: ["RecorderCore", .product(name: "FITSwiftSDK", package: "fit-swift-sdk")]),
        .testTarget(name: "TrackFilesTests", dependencies: ["TrackFiles", "RecorderCore"]),
        .target(name: "RuneContract"),
        .testTarget(name: "RuneContractTests", dependencies: ["RuneContract"]),
        .target(name: "RunSpace", dependencies: ["Atproto", "RecorderCore", "TrackFiles"]),
        .testTarget(name: "RunSpaceTests", dependencies: ["RunSpace", "Atproto", "RecorderCore", "SQLiteRecordingStore", "TrackFiles"]),
        .executableTarget(name: "RunSpaceProbe", dependencies: ["RunSpace", "Atproto", "RecorderCore"]),
        .executableTarget(name: "RecorderProbe", dependencies: ["RecorderCore", "SQLiteRecordingStore"]),
        .testTarget(name: "RecorderTests", dependencies: ["RecorderCore", "SQLiteRecordingStore", "CSQLite"])
    ]
)
