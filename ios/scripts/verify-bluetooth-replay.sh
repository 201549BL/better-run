#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
replay_directory=$(mktemp -d "${TMPDIR:-/tmp}/better-run-bluetooth-replay.XXXXXX")
trap 'rm -rf "$replay_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name RecorderCore \
    -module-cache-path "$replay_directory/cache" -emit-module-path "$replay_directory/RecorderCore.swiftmodule" \
    Recorder/Sources/RecorderCore/*.swift -o "$replay_directory/libRecorderCore.dylib"
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name SQLiteRecordingStore \
    -module-cache-path "$replay_directory/cache" -emit-module-path "$replay_directory/SQLiteRecordingStore.swiftmodule" \
    -I "$replay_directory" -I Recorder/Sources/CSQLite -L "$replay_directory" -lRecorderCore -lsqlite3 \
    Recorder/Sources/SQLiteRecordingStore/*.swift -o "$replay_directory/libSQLiteRecordingStore.dylib"
swiftc -swift-version 6 -parse-as-library -module-cache-path "$replay_directory/cache" \
    -I "$replay_directory" -I Recorder/Sources/CSQLite -L "$replay_directory" -lRecorderCore -lSQLiteRecordingStore \
    -Xlinker -rpath -Xlinker "$replay_directory" App/Recording/HeartRateLink.swift scripts/HeartRateLinkReplay.swift \
    -o "$replay_directory/replay"
"$replay_directory/replay"
