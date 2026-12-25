# Better Run in Rune

Rune draws the Android app's pages, and two parts of the iPhone's recording screen. The desktop preview shows the Android pages with the samples in `contract/`.

Both apps are moving to native screens. Build new ones in Swift or Kotlin, not here.

A host sends one JSON message for the screen it wants, and Rune sends back what the runner pressed. [`src/model.rs`](src/model.rs) defines both. A missing or unknown field is an error. The samples in `contract/` are checked by the Rust, Swift and Kotlin tests, so a message can't change on one side only.

## Desktop development

Install Rust with rustup and add Cargo’s bin directory to your `PATH`. The toolchain file selects Rust `1.99.1`. Run these commands from `rune-app/`.

```sh
cargo install --locked --git https://github.com/anomalyco/rune \
  --rev 91e2fb895f8d14243879a495ba23579ce3c38906 rune-cli
rune doctor
rune check --pins-only
cargo test --locked
cargo run --locked
```

For live patches on macOS or Linux, put Dioxus CLI `0.7.10` on `PATH` and run `rune dev --mode hot`. Eligible edits inside `src/android_pages.rs` and `src/android_record.rs` update the running preview. Structural changes trigger a rebuild and restart. `rune dev --mode restart` starts the watch loop with Cargo alone. [Dioxus downloads](https://github.com/DioxusLabs/dioxus/releases/tag/v0.7.10) · [Rune CLI guide](https://github.com/anomalyco/rune/blob/91e2fb895f8d14243879a495ba23579ce3c38906/crates/rune-cli/README.md)

The desktop binary can render snapshots at mobile dimensions.

```sh
cargo run --locked -- --size 402x800 --snap /tmp/better-run-history.png
cargo run --locked -- --size 402x800 --scene recording --snap /tmp/better-run-recording.png
cargo run --locked -- --size 402x800 --scene run --snap /tmp/better-run-run.png
```

The other scenes are `ready`, `recovery`, `review` and `account`.

## iOS

Rune draws the compact recording metrics and the expanded splits. SwiftUI draws everything else, and handles taps and VoiceOver for those two as well.

From the repository root on Apple Silicon, set `SIM_UDID` to a dedicated booted simulator from `xcrun simctl list devices booted`.

```sh
rustup target add --toolchain 1.99.1 aarch64-apple-ios-sim
xcodebuild -project ios/BetterRun.xcodeproj -scheme BetterRun \
  -destination "platform=iOS Simulator,id=$SIM_UDID" \
  -derivedDataPath ios/.build/rune CODE_SIGNING_ALLOWED=NO build
xcrun simctl install "$SIM_UDID" ios/.build/rune/Build/Products/Debug-iphonesimulator/BetterRun.app
xcrun simctl launch "$SIM_UDID" no.eirikbjorndal.BetterRun
```

For a signed iPhone build, add `aarch64-apple-ios` to the same Rust toolchain and use the existing signing configuration. See [the iPhone app](../ios/README.md) and [sign-in setup](../sign-in/README.md).

## Android

Install Android SDK platform 36, build tools 36.0.0, platform-tools, and NDK 29.0.14206865. Put Kotlin `2.2.21` and JDK `21` on `PATH`, and set `ANDROID_HOME` and `JAVA_HOME`. Set `ANDROID_NDK_HOME` if the NDK is installed outside the SDK.

Set `RUNE_CHECKOUT` to a checkout of [the pinned Rune revision](https://github.com/anomalyco/rune/tree/91e2fb895f8d14243879a495ba23579ce3c38906). Run these commands from `rune-app/`.

```sh
rustup target add aarch64-linux-android
./scripts/android.sh "$RUNE_CHECKOUT"
```

The script builds `target/android/better-run-rune-arm64-v8a.apk` with a local debug key. For installation and launch, set `ANDROID_SERIAL` to a running ARM64 emulator or device from `adb devices` and add `--install`. Use the same pinned Rune checkout for the Android host and the Rust dependency.

Most of the rules don't need Android. They are plain Kotlin in three folders in `android/src/com/betterrun/runepreview/`:

- `recorder/`: the run and its readings, how they are stored, keeping them safe, and every number worked out from them.
- `screens/`: the messages to and from Rune, which screen shows, and what it says when something fails.
- `json/`: reading and writing JSON.

Their tests run on your computer with the Kotlin compiler and JDK above:

```sh
./scripts/test-kotlin.sh
```

They read the iPhone's recordings in `ios/Recorder/Tests/Fixtures/` and expect the numbers in its `index.json`, so a finished run shows the same on both phones. `contract/android-export.json` is a run that the Android app exported, and the tests on both sides expect the same numbers from it. `android/test/stored-bodies.txt` has rows from an earlier build's database. They must stay readable, so add to that file and don't change it.

The default Vulkan driver crashed during renderer startup on the API 36 emulator used for this preview. Launching that emulator with `-gpu swiftshader -feature -Vulkan` let Rune use OpenGL ES.

The Android interface follows the iPhone layout with Android system bars, tab navigation, back controls, permission prompts, and the document picker. The recording screen uses an interactive OpenStreetMap view with pan, zoom, recentering, and visible attribution. Rune renders the recording metrics, sensor drawer, History, Account, and run details.

The Android app provides local recording, recovery, a local history, and raw JSON export. AT Protocol sign-in and cloud backup aren't built for Android yet. The recording service and Bluetooth permissions are specific to Android, so use a physical phone and a belt for hardware acceptance testing.

When a write fails, the app holds new readings in memory and tries again by itself. After 1,000 readings or 1 MiB it stops listening until a write works, and says so on the recording screen. If SQLite can't read the recordings database, the app moves it to a `recordings-damaged-<UTC time>` folder in its private storage and starts a new one. It never deletes the damaged one.

On a phone or emulator, every change needs a new build and install. Only the desktop preview can patch live.
