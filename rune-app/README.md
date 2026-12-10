# Better Run in Rune

Rune is the default mobile build for Better Run on iPhone and Android. The desktop preview uses synthetic recordings from Better Run’s Swift test fixtures.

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

For live patches on macOS or Linux, put Dioxus CLI `0.7.10` on `PATH` and run `rune dev --mode hot`. Eligible edits inside `src/view.rs` update the running preview. Structural changes trigger a rebuild and restart. `rune dev --mode restart` starts the watch loop with Cargo alone. [Dioxus downloads](https://github.com/DioxusLabs/dioxus/releases/tag/v0.7.10) · [Rune CLI guide](https://github.com/anomalyco/rune/blob/91e2fb895f8d14243879a495ba23579ce3c38906/crates/rune-cli/README.md)

The desktop binary can render snapshots at mobile dimensions.

```sh
cargo run --locked -- --size 402x800 --snap /tmp/better-run-history.png
cargo run --locked -- --size 402x800 --scene record --snap /tmp/better-run-record.png
cargo run --locked -- --size 402x800 --scene detail --snap /tmp/better-run-detail.png
```

To refresh the preview data after the Swift fixtures change, run `cargo test --locked regenerate_history_samples -- --ignored`. The regular test suite checks that `samples/history.json` matches the Swift fixtures.

## iOS

The default **BetterRun** Xcode scheme embeds Rune in the compact recording metrics, expanded recording splits, and the Account status shown when cloud backup is unconfigured. SwiftUI provides the original Liquid Glass navigation, MapKit, recording controls, rounded workout numerals, History, and account workflows. Both schemes use the original app ID, SQLite recorder, Keychain, background capabilities, Live Activity, and cloud client. The **BetterRunSwiftUI** reference scheme draws all screens in SwiftUI for comparison.

From the repository root on Apple Silicon, set `SIM_UDID` to a dedicated booted simulator from `xcrun simctl list devices booted`.

```sh
rustup target add --toolchain 1.99.1 aarch64-apple-ios-sim
xcodebuild -project ios/BetterRun.xcodeproj -scheme BetterRun \
  -destination "platform=iOS Simulator,id=$SIM_UDID" \
  -derivedDataPath ios/.build/rune CODE_SIGNING_ALLOWED=NO build
xcrun simctl install "$SIM_UDID" ios/.build/rune/Build/Products/DebugRune-iphonesimulator/BetterRun.app
xcrun simctl launch "$SIM_UDID" no.eirikbjorndal.BetterRun
```

For a signed iPhone build, add `aarch64-apple-ios` to the same Rust toolchain and use the existing signing and backend configuration. See [iPhone development](../docs/DEVELOPMENT.md) and [backend setup](../backend/README.md).

## Android

Install Android SDK platform 36, build tools 36.0.0, platform-tools, and NDK 29.0.14206865. Put Kotlin `2.2.21` and JDK `21` on `PATH`, and set `ANDROID_HOME` and `JAVA_HOME`. Set `ANDROID_NDK_HOME` if the NDK is installed outside the SDK.

Set `RUNE_CHECKOUT` to a checkout of [the pinned Rune revision](https://github.com/anomalyco/rune/tree/91e2fb895f8d14243879a495ba23579ce3c38906). Run these commands from `rune-app/`.

```sh
rustup target add aarch64-linux-android
./scripts/android.sh "$RUNE_CHECKOUT"
```

The script builds `target/android/better-run-rune-arm64-v8a.apk` with a local debug key. For installation and launch, set `ANDROID_SERIAL` to a running ARM64 emulator or device from `adb devices` and add `--install`. Use the same pinned Rune checkout for the Android host and the Rust dependency.

The default Vulkan driver crashed during renderer startup on the API 36 emulator used for this preview. Launching that emulator with `-gpu swiftshader -feature -Vulkan` let Rune use OpenGL ES.

The Android interface follows the iPhone layout with Android system bars, tab navigation, back controls, permission prompts, and the document picker. The recording screen uses an interactive OpenStreetMap view with pan, zoom, recentering, and visible attribution. Rune renders the recording metrics, sensor drawer, History, Account, and run details.

The Android app provides local recording, recovery, a local history, and raw JSON export. Apple account authentication, cloud backup and coaching on Android require an Android-compatible account flow. The recording service and Bluetooth permissions are specific to Android, so use a physical phone and a belt for hardware acceptance testing.

Mobile development uses build, install, and launch. The [migration research](../docs/rune-migration-research.md) records the desktop hot-patch measurements.
