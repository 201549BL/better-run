# Better Run

A personal iPhone run recorder for independent GPS and one selected Bluetooth heart-rate belt. The phone records and recovers locally. A finished run stays pending until the cloud confirms the save, then appears in History on signed-in devices.

A 33-minute indoor trial with the phone locked and offline kept its GPS and HRM 200 data. Outdoor route quality, deliberate reconnection and battery use are not yet verified on the device.

Sign in with Apple from **Account**. [Backend](backend/README.md) runs the Effect API on Cloudflare. History and Run Detail use saved metrics, and export downloads the full recording. The former Cloud prototype is kept at the `archive/cloud-prototype` tag. Product requirements are in [docs/SPEC.md](docs/SPEC.md).

## Layout

- `ios/` holds the iPhone app: `App/`, `UITests/`, the XcodeGen `project.yml` and generated `BetterRun.xcodeproj`, the `Recorder/` Swift package, verification `scripts/`, and the `formal/` durability model.
- `backend/` holds the Effect Worker on Cloudflare.
- `docs/` holds the product spec and research notes.

## Build and test

Use Xcode 27.2's Swift 6.4.2 toolchain and XcodeGen. The minimum is iOS 26. The core has no remote dependencies.

From the `ios/` directory:

```sh
mkdir -p /private/tmp/better-run-module-cache
CLANG_MODULE_CACHE_PATH=/private/tmp/better-run-module-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/better-run-module-cache \
swift test --package-path Recorder --scratch-path .build/host --disable-sandbox
./scripts/verify-persistence.sh
./scripts/verify-bluetooth-replay.sh
xcodegen generate
xcodebuild -project BetterRun.xcodeproj -scheme BetterRun \
  -destination 'generic/platform=iOS' -derivedDataPath .build/device \
  CODE_SIGNING_ALLOWED=NO build
xcodebuild -project BetterRun.xcodeproj -scheme BetterRun \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/simulator \
  CODE_SIGNING_ALLOWED=NO build
```

Regenerate the committed Xcode project after changing `project.yml`. The Bluetooth replay runs production policy against scripted events. It does not operate a radio or prove locked delivery.

Run the BetterRun scheme’s UI tests on a dedicated test simulator. See [Backend setup and integration tests](backend/README.md) for the local Worker and signed-device configuration.

## Check recording durability

From the `ios/` directory:

```sh
python3 scripts/check-recording-durability.py
```

The bounded TLA+ model checks whether a visible saved state can precede durable run data. Controlled schedules also exercise the actual Swift recorder, delivery queue and SQLite store. The [recording-durability skill](.agents/skills/recording-durability/SKILL.md) explains the promise, bounds, exit codes and how to keep the model in sync with the source. This does not replace the physical-device checks below.

## Record a trial

For a physical device, select the BetterRun scheme and your development team in Xcode. The project retains HealthKit entitlement for an optional workout. Keep both `location` and `bluetooth-central` background modes. The account holder has already approved this app's development-profile setup and installation.

1. Wear the HRM 200 in open mode. In **Record**, drag up the bottom drawer and tap **Find heart-rate belts**. Allow Bluetooth and Precise Location when requested.
2. Select your belt from the list. Record looks for GPS automatically. Wait for a GPS fix within 50 metres and 10 seconds, and a live BPM value if you’re using a belt.
3. Tap **Start**. If a selected belt has no live reading yet, you can wait or confirm that you want to start with GPS only. Confirm that **Recording** appears and the active timer increases. Drag up the drawer during the run to check GPS and heart rate. The selected peripheral remains fixed for that run. If its signal drops, GPS continues while the app reconnects to the same belt.
4. Lock the screen during the physical trial. Recording retains normal automatic locking. Pause keeps raw capture active while excluding the paused interval from active duration.
5. Tap **Finish** while recording or paused. The review sheet shows the route, splits, and other run stats. Swipe it down or tap **Back to run** to return to the paused run, then tap **Resume** to continue. **Save** and **Discard** return Record to Start. Once the server confirms a saved run, it appears in **History** and you can download its full JSON there. If the phone is offline, it keeps the save pending until it can retry.
6. After an interruption, resume explicitly, save the recorded portion, or discard. Reopening closes the prior interval at its last durable checkpoint. Reconnecting a belt does not restore time or readings that were not recorded.

Discovery and preview stop when the app enters the background. A recording continues. The recording screen distinguishes readiness, an active run, a saved run and interruption. Explanations beside Start identify missing GPS or belt readiness. History can be browsed during another recording without changing that recording. Diagnostics remain available from the recording screen. The optional HealthKit workout can fail without preventing local recording or saving. The app does not read HR from HealthKit. Legacy HealthKit recordings remain inspectable and saveable; starting Bluetooth capture requires a new run.

Garmin documents [HRM 200 connection modes and pairing](https://www8.garmin.com/manuals/webhelp/GUID-0051374C-9A59-48A9-9E6F-ED99E5B0EF39/EN-US/GUID-F3038D0B-4C93-4D16-A964-4247C2338F4D.html). Apple documents [background Bluetooth processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html).

## Data and storage

GPS retains its source timestamps. Standard Bluetooth HR measurements supply no sensor timestamp, so their time is explicitly the phone's callback receipt time. Each notification keeps its original bytes, source peripheral identity, receipt UTC, monotonic uptime and clock epoch. Identical packets remain distinct notifications. Malformed packets, zero BPM and supported-but-undetected contact are retained without a usable BPM value. Optional bytes remain available for later analysis. See the [Bluetooth Heart Rate Service specification](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/HRS_v1.0/out/en/index-en.html).

New runs use format 2. Bluetooth evidence has the `bluetoothReceipt` tag and original packet encoded as base64. It has no invented HealthKit sample UUID or measurement timestamp. Existing format-1 HealthKit observations retain their real UUIDs and intervals when decoded and exported. Older binaries cannot be assumed to read new Bluetooth records.

The store is `Library/Application Support/Recordings/recordings.sqlite`, with WAL and shared-memory sidecars. The directory and files use complete-until-first-user-authentication protection. Actual locked writes must be verified on the phone. Prefer the transaction-consistent JSON export over copying a live database without its WAL.

`RecorderCore` owns lifecycle and monotonic timing. `SQLiteRecordingStore` owns synchronous WAL/FULL transactions. `AppleCapture` binds native capture to run generations and durable delivery. `HeartRateLink` owns Bluetooth discovery, selected-peer connection and reconnect attempts. Read-only history uses the recorder's existing store. A pure, versioned calculator derives results from committed inspections; raw data and its schema remain unchanged.

The host probe checks separate-process recovery without generating sensor observations:

```sh
swift run --package-path ios/Recorder recorder-probe start /private/tmp/trial.sqlite
swift run --package-path ios/Recorder recorder-probe inspect /private/tmp/trial.sqlite
swift run --package-path ios/Recorder recorder-probe save /private/tmp/trial.sqlite
```

## Limits before daily use

The target is a checkpoint every two seconds and delivered data durable within five seconds. iOS scheduling and storage faults can miss it; the diagnostics report measured delays. Uncommitted memory cannot survive termination. Automatic Bluetooth process restoration is deferred. Recovery requires reopening and an explicit action.

The native queue stops capture at 1,000 queued observations or 1 MiB of packet bytes, retaining the complete callback that crosses the limit. The recorder separately bounds pending observations at 10,000. Durable drains split oversized callbacks into bounded chunks and advance their cursor only after all associated observations are committed. Failed batches remain available for retry, and save stays incomplete until the durable drain succeeds.

Bluetooth freshness uses receipt uptime within the same clock epoch. Ten seconds is the provisional live-preview threshold. Disconnection and unusable packets clear live BPM immediately. Ambiguous sensor timing withholds affected coverage. Results exclude pauses and preserve gaps; absent evidence appears unavailable. The default offline trace needs no map tiles. Optional MapKit imagery may need connectivity. Run reports and grading remain future work.
