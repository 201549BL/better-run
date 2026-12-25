# Develop Better Run

This page covers how the iPhone app is built, how to test it, and how to run a recording trial on a phone. The Worker has its own guide in the [sign-in README](../sign-in/README.md). The recording format and the recorder's limits are in [Recording data and limits](RECORDING.md).

## How the app fits together

```mermaid
flowchart LR
  subgraph phone["iPhone app (ios/)"]
    gps["Core Location"] --> capture["AppleCapture"]
    belt["HeartRateLink<br/>(Bluetooth belt)"] --> capture
    capture --> core["RecorderCore"]
    core <--> store[("SQLiteRecordingStore")]
    core --> space["RunSpace"] --> atproto["Atproto"]
  end
  worker["Sign-in Worker<br/>(sign-in/)"]
  pds[("Runner's PDS<br/>private ring")]
  atproto -- "client assertions" --> worker
  atproto -- "sign-in and runs" --> pds
```

| Component | Responsibility |
|---|---|
| `HeartRateLink` | Bluetooth discovery, the connection to the selected belt, and reconnect attempts |
| `AppleCapture` | Binds GPS and Bluetooth capture to the current run and delivers readings durably |
| `RecorderCore` | Run lifecycle, monotonic timing, checkpoints, and recovery |
| `SQLiteRecordingStore` | Synchronous WAL transactions with `FULL` sync |
| `Atproto` | Sign-in with an AT Protocol account. Holds the device's DPoP key and tokens, and refreshes them |
| `RunSpace` | The private ring in the runner's account: the upload queue, saves, history, downloads and deletes |
| `sign-in/` | The [Effect](https://effect.website) Worker at `better-run.app`. Signs client assertions for the app |

History reads from the recorder's existing store. A pure, versioned calculator derives the metrics from committed recordings and never changes the raw data.

## Repository layout

- `ios/` is the iPhone app:
  - `App/` holds the app: its screens, sensors and platform code, with a folder for each feature.
  - `RunActivityWidget/` is the Live Activity. `RunActivity/` holds what it shares with the app.
  - `Recorder/` is a Swift package with the recorder core, SQLite store, AT Protocol client, and the `recorder-probe` and `run-space-probe` tools.
  - `UITests/` holds the UI tests.
  - `formal/` holds the TLA+ recording-durability model.
  - `scripts/` holds the verification scripts.
  - `project.yml` is the XcodeGen spec. `BetterRun.xcodeproj` is generated from it and committed.
- `sign-in/` is the sign-in Worker.
- `rune-app/` holds the Rune views, desktop preview, and Android host.
- `scripts/` holds the check command.
- `docs/` holds the product spec, the [coding standards](standards/README.md), these guides, and research notes.

The former Cloud prototype is kept at the `archive/cloud-prototype` tag. The earlier backend, with Apple sign-in, run storage and coaching, was last in the repository at commit `b1246a1`. Its Worker, `better-run-backend`, is still deployed. Before you remove it, export the recordings in its R2 bucket and add them with `run-space-probe import`.

## Mobile UI

Use Rune for new interface components intended for both phones. The iPhone and Android hosts provide platform controls and workflows such as navigation, maps, permission prompts, and system pickers. Swift on iPhone and Kotlin on Android own capture, recording rules, and local storage. The hosts pass display data to Rune and handle the actions it sends back.

## Build and test

You need Xcode 27.3 with the Swift 6.4.4 toolchain, XcodeGen, Node, and the [pinned Rune and Rust setup](../rune-app/README.md). The app targets iOS 26 or later. The Swift recorder package's only remote dependency is Garmin's FIT library.

Run the everyday checks from the repository root before every push:

```sh
./scripts/check.sh
```

| Part | What it checks |
|---|---|
| `swift` | The recorder package's tests, and recovery across separate processes |
| `replays` | The shared fixtures, and the Bluetooth policy against scripted events |
| `rust` | The Rune screens |
| `kotlin` | The Android recorder |
| `worker` | The sign-in Worker's lint, types and tests |

Name parts to run only those, such as `./scripts/check.sh swift worker`. The same parts run on GitHub for each pull request and each push to `main`. Three slower parts run only when you name them, or with `all`: `durability`, `ui` and `android`. A part that can't run counts as failed.

The Bluetooth replay doesn't use a radio, and it doesn't prove delivery while the phone is locked.

### Test the screens

Boot a simulator that nothing else uses, then run:

```sh
SIM_UDID=<simulator> ./scripts/check.sh ui
```

The script builds the BetterRun scheme, allows location, and starts a simulated GPS route. Each test gets storage of its own through `BETTER_RUN_TEST_DATA`, so it never sees another test's runs. The tests don't sign in. AT Protocol sign-in needs a Worker on a public HTTPS address, and the app's associated domain has to match it. See the [sign-in README](../sign-in/README.md).

### Build for a phone

From `ios/`:

```sh
xcodebuild -project BetterRun.xcodeproj -scheme BetterRun \
  -destination 'generic/platform=iOS' -derivedDataPath .build/device \
  CODE_SIGNING_ALLOWED=NO build
```

After you change `project.yml` or add a file, run `xcodegen generate` and commit the Xcode project.

### Check recording durability

From `ios/`:

```sh
python3 scripts/check-recording-durability.py
```

A bounded TLA+ model checks that the app can't show a run as saved before its data is durable. Controlled schedules then run the real Swift recorder, delivery queue, and SQLite store through the same cases. The [recording-durability skill](../.agents/skills/recording-durability/SKILL.md) explains the guarantee, the bounds, the exit codes, and how to keep the model in sync with the source. This check doesn't replace a trial on the phone.

### Probe recovery on the host

`recorder-probe` checks recovery across separate processes without sensor data. Run these from the repository root:

```sh
swift run --package-path ios/Recorder recorder-probe start /private/tmp/trial.sqlite
swift run --package-path ios/Recorder recorder-probe inspect /private/tmp/trial.sqlite
swift run --package-path ios/Recorder recorder-probe save /private/tmp/trial.sqlite
```

## Record a trial on the phone

To install on a phone, select the BetterRun scheme and your development team in Xcode. Keep the `location` and `bluetooth-central` background modes. The project keeps the HealthKit entitlement for an optional workout.

1. Put the HRM 200 in open mode and wear it.
2. In **Record**, drag up the grip to open **Sensors**, then tap **Find heart-rate belts**. Allow Bluetooth and Precise Location when asked.
3. Tap **Connect** next to your belt the first time you use it. Record looks for GPS on its own. Wait for a GPS fix within 50 metres and 10 seconds, and for **Belt ready** if you use a belt.
4. Tap **Start** with a ready belt, or **Start without heart rate** for a GPS-only run. If the selected belt has no live reading yet, wait or confirm that you want to start without heart rate. Check that **Recording** appears and the timer counts up.
5. Lock the screen for the rest of the trial. With Live Activities enabled, Better Run shows active time, distance, and average pace when available. Recording doesn't change automatic locking.
6. During the run, drag up the drawer to check GPS and heart rate. If the belt's signal drops, GPS continues and the app reconnects to the same belt. **Pause** keeps capturing raw data but leaves the paused interval out of active duration.
7. Tap **Finish**. The review sheet shows the route, splits, and run stats. To keep running, swipe it down or tap **Back to run**, then tap **Resume**.
8. Tap **Save** or **Discard**. Record returns to **Start**. The run waits under **Not synced** in **History**. Once your account confirms the save, it moves to the main list. You can export its `.fit` file from either place.

If the run is interrupted, reopen the app and choose to resume, save the recorded portion, or discard. The interrupted interval ends at its last durable checkpoint. Reconnecting a belt doesn't restore readings that were never recorded.

Some behaviour to expect:

- The app remembers the selected belt and reconnects for a fresh preview when you return to **Record**. Use **Choose a different belt** or **Forget belt** to change the saved selection. Discovery and preview stop when you leave **Record** or the app goes to the background. A recording keeps going.
- The recording screen tells apart readiness, an active run, a saved run, and an interruption. The text beside **Start** names whatever is missing.
- You can browse **History** during a recording without affecting it. **Diagnostics** is on the recording screen.
- The optional HealthKit workout can fail without stopping recording or saving. The app never reads heart rate from HealthKit.
- Older HealthKit recordings can still be inspected and saved. Bluetooth capture needs a new run.

Background reading: Garmin's [HRM 200 connection modes and pairing](https://www8.garmin.com/manuals/webhelp/GUID-0051374C-9A59-48A9-9E6F-ED99E5B0EF39/EN-US/GUID-F3038D0B-4C93-4D16-A964-4247C2338F4D.html) and Apple's [background Bluetooth processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html).
