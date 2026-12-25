# Onboarding for developers

This page explains how Better Run is put together, what its terms mean, and which rules your changes have to keep. For building, testing and phone trials, see [Develop Better Run](DEVELOPMENT.md).

## The app in one minute

Better Run records a run with the phone's GPS and a Bluetooth heart-rate belt. When the run is saved, the iPhone app uploads it to a private space in the runner's own [AT Protocol](https://atproto.com) account, the kind of account Bluesky uses. Better Run has no server that stores runs.

Three ideas explain most of the code:

1. **Never lose a recording.** Readings are written to the phone every two seconds, and the original is deleted only after the runner's account is confirmed to hold the run.
2. **The runner owns the data.** Runs use a shared public format, so other apps can read them, and Better Run can show runs that other apps saved.
3. **Show only what was measured.** Missing GPS or heart rate stays missing. The app never fills it in or shows it as zero.

## The whole system

```mermaid
flowchart LR
  gps["Phone GPS"]
  belt["Heart-rate belt"]
  subgraph phone["Runner's phone"]
    ios["iPhone app<br/>Swift, some Rune"]
    android["Android app<br/>Kotlin and Rune"]
  end
  worker["Sign-in Worker<br/>better-run.app"]
  pds[("Runner's PDS<br/>private ring")]
  others["Other fitness apps"]

  gps --> ios
  gps --> android
  belt --> ios
  belt --> android
  ios -- "proof of app identity" --> worker
  ios -- "sign-in and runs" --> pds
  others <-- "same format" --> pds
```

- **iPhone** is the complete app: recording, history, sign-in and backup.
- **Android** records, recovers, shows and exports runs. It has no sign-in or backup yet.
- **The Worker** only vouches that a sign-in request comes from Better Run. It never sees tokens or runs.
- **The PDS** is the server that hosts the runner's account. It could be Bluesky's or anyone else's.

## Project structure

```text
better-run/
├── ios/
│   ├── App/                    iPhone app: screens, sensors, account
│   ├── Recorder/               Swift package with everything that isn't UI
│   │   ├── Sources/            the modules shown in the next diagram
│   │   └── Tests/              package tests and shared fixtures
│   ├── RunActivity/            data shared with the Live Activity
│   ├── RunActivityWidget/      lock-screen Live Activity
│   ├── UITests/                UI tests for the SwiftUI-only scheme
│   ├── RuneUITests/            UI tests for the default scheme
│   ├── formal/                 TLA+ model of saving a run
│   ├── scripts/                build and verification scripts
│   └── project.yml             source of truth for the Xcode project
├── rune-app/
│   ├── src/                    Rune views in Rust, for both phones and desktop
│   └── android/                Android app in Kotlin
├── sign-in/                    Cloudflare Worker in TypeScript, using Effect
├── docs/                       spec, guides and research notes
└── .agents/skills/             instructions for coding agents
```

`ios/BetterRun.xcodeproj` is generated from `project.yml` and committed. Edit the YAML, not the project.

## Inside the iPhone app

The logic lives in a Swift package, `ios/Recorder`, so it can be tested on a Mac without a phone. The app target adds screens and Apple's sensor APIs. Arrows mean "depends on". The app also imports the lower modules directly, which the diagram leaves out.

```mermaid
flowchart TD
  app["App<br/>screens, sensors, account"]
  space["RunSpace<br/>upload queue, history, shared format"]
  sqlite["SQLiteRecordingStore<br/>recordings on disk"]
  atproto["Atproto<br/>sign-in, tokens, requests"]
  files["TrackFiles<br/>.fit, .gpx and .tcx"]
  core["RecorderCore<br/>run states, timing, metrics"]
  fit["Garmin FIT SDK"]

  app --> space
  app --> sqlite
  space --> atproto
  space --> files
  space --> core
  sqlite --> core
  files --> core
  files --> fit
```

`RecorderCore` and `Atproto` depend on none of the others. Keep it that way: `RecorderCore` reaches storage and sensors only through the `RecordingStore` and `CaptureDriver` protocols.

In the app target, a few types own most of the behaviour:

| Type | Owns |
|---|---|
| [`RunModel`](../ios/App/RunModel.swift) | The current run, the two-second checkpoint timer, and the actions behind Start, Pause and Finish |
| [`AccountModel`](../ios/App/AccountModel.swift) | Sign-in state, uploads and retries, and the History list |
| [`AppleCapture`](../ios/App/AppleCapture.swift) | GPS, the optional HealthKit workout, and handing readings to the recorder |
| [`HeartRateLink`](../ios/App/HeartRateLink.swift) | Finding, connecting to and reconnecting the belt |
| [`Recorder`](../ios/Recorder/Sources/RecorderCore/Recorder.swift) | Every change to a run's state. It is an actor, so changes happen one at a time |
| [`RunQueue`](../ios/Recorder/Sources/RunSpace/RunQueue.swift) | Which runs still need uploading, and the phone's own copies |
| [`RunSpace`](../ios/Recorder/Sources/RunSpace/RunSpace.swift) | Reading and writing runs in the runner's account |

## Life of a run

### 1. Recording

Sensor callbacks can arrive in bursts, or while storage is slow. Readings therefore pass through a queue that keeps them until the recorder has taken them.

```mermaid
sequenceDiagram
  participant S as GPS and belt
  participant C as AppleCapture
  participant Q as CaptureDeliveryQueue
  participant R as Recorder
  participant D as SQLite

  S->>C: reading
  C->>Q: enqueue with the run's generation
  Q->>R: ingest
  Note over R: held in memory
  loop every 2 seconds
    R->>D: commit readings, events and checkpoint together
    D-->>R: committed
  end
  Note over C,D: Finish
  R->>C: stop at this moment
  R->>Q: drain what is left
  Q->>R: remaining readings
  R->>D: commit, then show the review
```

The order in the last part matters. A run becomes ready for review only after capture has stopped and every queued reading is in SQLite.

### 2. Run states

```mermaid
stateDiagram-v2
  [*] --> starting
  starting --> recording
  starting --> interrupted: start failed
  recording --> paused
  paused --> recording
  recording --> finishing: Finish
  paused --> finishing: Finish
  finishing --> reviewing: all readings stored
  reviewing --> recording: Resume
  reviewing --> saved: Save
  reviewing --> discarded: Discard
  recording --> interrupted: app ended
  paused --> interrupted: app ended
  interrupted --> recording: Resume
  interrupted --> finishing: Review
  interrupted --> discarded: Discard
  saved --> [*]
  discarded --> [*]
```

- Only one unfinished run can exist. A unique index in SQLite enforces it.
- An interrupted run ends at its last checkpoint. The app never assumes it kept recording after that.
- The code also has a `saving` state, for finishing without a review. The app's screens don't use that path.

### 3. Upload

```mermaid
sequenceDiagram
  participant A as AccountModel
  participant Q as RunQueue
  participant S as RunSpace
  participant P as Runner's PDS
  participant R as Recorder

  A->>Q: upload a saved run
  Q->>Q: write run.fit and fix the record key
  Q->>S: save
  S->>P: is this key already used?
  S->>P: upload the .fit file
  S->>P: has another app saved this workout?
  S->>P: write the activity record
  S->>P: read back the record and the file
  P-->>S: both match
  S-->>Q: confirmed
  A->>Q: reclaim
  Q->>R: delete the original recording
```

- **Retries are safe.** The file and key are fixed before the first attempt, so repeating an upload can't create a second copy.
- **Another app may have saved the run first.** Better Run then adds no second record. It counts the run as synced and keeps its own `.fit` file on the phone.
- **If the server can't be reached,** the app retries after 5 seconds and doubles the wait up to 2 minutes. It also tries when the app returns to the foreground.
- **A run belongs to the account that was signed in when it started.** It never uploads to a different one. Runs recorded signed out wait until the runner adds them.

### 4. Where the data is

```mermaid
flowchart LR
  raw[("recordings.sqlite<br/>every raw reading")]
  fit["run.fit and item.json<br/>in PendingRuns"]
  pds[("Runner's PDS<br/>activity record and .fit")]

  raw -- "saved, upload prepared" --> fit
  fit -- "uploaded" --> pds
  pds -. "read back, so the raw recording is deleted" .-> raw
```

After a confirmed upload, the phone keeps `run.fit` so History works offline. The raw Bluetooth packets, rejected GPS fixes and receipt times are gone. That loss is a deliberate trade for a format any app can read. The exception is a run during which the phone's clock changed: the file may not hold all of it, so the recording stays.

## Showing runs

Every finished run opens on the same page, whether Better Run or another app recorded it, and whether or not it has been uploaded.

```mermaid
flowchart LR
  own["Recording on the phone"] --> doc["RunDocument<br/>record and .fit"]
  ring["Private ring"] --> hist["RunHistory<br/>each workout once"]
  pub["Runner's public records"] --> hist
  copies["Copies on the phone"] --> hist
  doc --> page["RunPage"]
  hist --> page
```

- The review screen reads the same record and file that will be uploaded, so what the runner approves is what gets saved.
- History can find one workout in several places. [`Workouts`](../ios/Recorder/Sources/RunSpace/Workouts.swift) groups the records using the shared format's rules.
- `RunPage` shows a section only when the run has data for it. **Never check which app made the run.**
- Values from other apps can be missing or wrong, so treat all of them as optional and untrusted.

Two calculators produce the numbers. [`RunMetricsCalculator`](../ios/Recorder/Sources/RecorderCore/RunMetricsCalculator.swift) works from raw recordings, and [`TrackMetrics`](../ios/Recorder/Sources/RecorderCore/Track.swift) works from track files. Neither changes its input. Raise `calculationVersion` when you change how the first one gets its results.

## Signing in

AT Protocol sign-in uses OAuth. The phone holds the tokens and a signing key, in the Keychain and the Secure Enclave. The Worker holds a different key, which proves the app's identity.

```mermaid
sequenceDiagram
  participant P as Phone
  participant W as Sign-in Worker
  participant H as AT Protocol servers

  P->>H: find the account and its sign-in server
  P->>W: get the app's metadata
  P->>P: create a device key
  P->>W: ask for an assertion, signed with the device key
  W-->>P: assertion valid for 60 seconds
  P->>H: start sign-in with the assertion
  H-->>P: runner approves in the browser
  P->>W: ask for a new assertion
  P->>H: exchange the code for tokens
  H-->>P: tokens tied to the device key
```

Each token refresh needs a new assertion too. If the Worker is down, recording and signed-in requests keep working until the access token expires.

The Worker's scope names what the app may touch: activity records in the private ring, `.fit` uploads, and the early recording format until old runs are converted. The ring's address is written in both [`RunSpace.swift`](../ios/Recorder/Sources/RunSpace/RunSpace.swift) and [`ClientAssertion.ts`](../sign-in/src/ClientAssertion.ts). Change them together, and expect runners to sign in again.

## Rune and Android

[Rune](https://github.com/anomalyco/rune) is a pre-release Rust UI framework, pinned to one commit. The host app sends it a JSON snapshot, and Rune draws it.

```mermaid
flowchart LR
  subgraph iphone["iPhone"]
    swift["SwiftUI"] -- "snapshot" --> r1["Rune"]
  end
  subgraph droid["Android"]
    ctl["RecordingController<br/>Kotlin"] -- "snapshot" --> r2["Rune"]
    r2 -- "actions" --> ctl
    ctl <--> db[("recordings.sqlite")]
  end
```

- **On iPhone**, Rune draws the compact run stats and the splits, plus an Account page in builds with no sign-in server configured. SwiftUI does everything else. The `BetterRunSwiftUI` scheme leaves Rune out.
- **On Android**, Rune draws most screens. Kotlin owns capture, storage, the map and navigation. All recording work runs on one worker thread inside `RecordingController`.
- **Android shares no recording code with iPhone.** It has its own states, storage and metrics, so a change to recording rules usually has to be made twice.

**Direction:** both apps are moving to native UI, Swift on iPhone and Kotlin on Android. Rune stays for now, but don't build new screens in it.

## Rules to keep

| Rule | Why |
|---|---|
| Show a run as saved only after its data is committed | A false "saved" can lose a run |
| Delete a recording only after the account is confirmed to hold the run | The phone may hold the only copy |
| Commit readings, events and the checkpoint in one transaction | Recovery depends on them agreeing |
| Never overwrite different data under an existing key | It may be another app's run, or the runner's edit |
| Never upload a run again without being asked | The runner may have deleted it on another device |
| Never change the runner's public records | Better Run only reads them |
| Keep tokens and device keys on the phone | A server holding everyone's keys could expose every run |
| Use only published parts of the shared format | Drafts change. The private ring is the one accepted exception |
| Keep recording when HealthKit, the network or the Worker fails | None of them is needed to record |

## Things that may surprise you

- **Better Run stores numbers as text in records.** AT Protocol records can't hold decimals, so distance is a string such as `"5012.3"`.
- **Clock time isn't trusted for durations.** They come from the phone's uptime. If the wall clock jumps during a run, the affected interval is marked ambiguous.
- **Belt readings have no timestamp of their own.** They carry the time the phone received them.
- **Pausing doesn't stop the sensors.** Readings during a pause are stored but left out of the results.
- **HealthKit isn't a heart-rate source.** It only provides an optional workout session.
- **Private doesn't mean encrypted.** Whoever runs the PDS can read the runs in it.
- **Replacing the Worker's key signs everyone out.** So does changing its address. The key has no backup copy.
- **There are leftovers from early builds.** `app.better-run.recording`, `EarlyUpload` and `convert` handle an old upload format that is no longer written.

## What the tests cover

There is no CI, so tests run only when someone runs them.

| Area | Covered by | Not covered |
|---|---|---|
| Recording, recovery, metrics | `RecorderTests`, persistence script | Real sensors, a locked phone |
| Belt connection | Bluetooth replay script | Real Bluetooth radio |
| Upload, history, sign-in | `RunSpaceTests`, against an in-memory `FakeHost` | Real accounts and servers |
| Track files | `TrackFilesTests` | Files from every app and watch |
| Screens | UI tests for each scheme | Signed-in screens |
| Saving without data loss | TLA+ model and controlled schedules | Its source mapping needs review after recent recorder changes |
| Worker | `sign-in/test` | The live deployment |
| Rune | Rust tests | The Android app, which has no tests of its own |

Read the [recording-durability skill](../.agents/skills/recording-durability/SKILL.md) before you change how runs are saved. It explains the guarantee, for people as well as agents.

## Where to make a change

| To change | Start in |
|---|---|
| Run states, timing or recovery | `RecorderCore/Recorder.swift` |
| Distance, pace, splits or heart-rate results | `RecorderCore/RunMetricsCalculator.swift`, `RunPerformance.swift`, `Track.swift` |
| What gets uploaded | `RunSpace/ActivityRecord.swift`, `RunDocument.swift` |
| Upload order, retries or local copies | `RunSpace/RunQueue.swift`, `App/AccountModel.swift` |
| Support for a track file format | `TrackFiles/` |
| The run page | `App/RunPage.swift`, `RunDetailView.swift` |
| The recording screen | `App/RecordView.swift` |
| History and Account | `App/AccountViews.swift`, `AccountView.swift`, `UnsyncedRunsView.swift` |
| The lock-screen activity | `App/RunLiveActivity.swift`, `RunActivityWidget/` |
| Sign-in permissions | `sign-in/src/ClientAssertion.ts` |
| Android recording | `rune-app/android/src/com/betterrun/runepreview/` |

Module paths are under `ios/Recorder/Sources/`, and `App/` and `RunActivityWidget/` are under `ios/`.

## Terms

### Runs and recording

| Term | Meaning |
|---|---|
| **Recording** | The raw readings, events and checkpoints of one run, in SQLite |
| **Activity** | The shared-format record of a run: totals, splits, simplified route |
| **Track** | A run over time, in memory. Both recordings and track files become one |
| **Track file** | A `.fit`, `.gpx` or `.tcx` file. Better Run writes `.fit` and reads all three |
| **Observation** | One GPS or heart-rate reading, kept as delivered |
| **Checkpoint** | A saved point in time with the active duration so far. Recovery starts from the last one |
| **Generation** | An ID for one stretch of capture. It changes when capture restarts, so late readings from an old stretch are refused |
| **Revision** | A counter that goes up with every commit to a run |
| **Epoch** | An ID for one launch of the app. Uptime can only be compared within one epoch |
| **Stop fence** | The moment capture stops accepting readings for a run |
| **Drain** | Moving every queued reading into the recorder, and into SQLite when finishing |
| **Retire, reclaim** | Deleting a recording after its upload is confirmed |
| **Belt** | The Bluetooth heart-rate monitor |

### Time and distance

| Term | Meaning |
|---|---|
| **Elapsed time** | Start to finish, pauses included |
| **Active time** | Elapsed time without pauses and interruptions |
| **Moving time** | Active time without standing still. Used for a finished run's average pace |
| **Split, lap** | One kilometre, or the last part of one. The app says split, the shared format says lap |
| **Gap** | A stretch without usable readings. Shown as missing |

### Accounts and storage

| Term | Meaning |
|---|---|
| **AT Protocol, atproto** | The open protocol behind Bluesky. Accounts can move between hosts |
| **PDS** | Personal Data Server, which hosts an account's data |
| **Handle, DID** | The readable account name, and the permanent ID behind it |
| **Lexicon** | A published schema for records. Runs use [`space.for-my.activity`](https://www.for-my.space/docs/lexicon) |
| **Space** | An access-controlled area of an account |
| **Ring** | The kind of space that holds runs. Better Run uses the one named `private` |
| **Record key** | A run's ID in the account. Made from the time, and never changed after the first upload attempt |
| **CID** | An ID computed from a file's contents, used to check uploads and downloads |
| **Blob** | A file stored in an account, here the `.fit` file |
| **DPoP** | A signed proof on each request that makes a stolen token useless without the device key |
| **Client assertion** | The Worker's short-lived signature that a request comes from Better Run |

### In the app

| Term | Meaning |
|---|---|
| **Not synced** | Finished runs that no account has confirmed |
| **Only on this iPhone** | An uploaded run that the account no longer has |
| **Snapshot** | The state sent to a view: `RecorderSnapshot` in Swift, JSON for Rune |
| **Probe** | A command-line tool that exercises the real code: `recorder-probe` and `run-space-probe` |

## Current state

As of 25 December 2026, Better Run is in personal testing and isn't ready to release. The main open points:

- Uploading in the `.fit` format hasn't been tested with a real account.
- Outdoor route quality, belt reconnection and battery use haven't been tested.
- It is unclear whether Garmin's FIT SDK licence allows distributing an app that includes it.
- The old backend is no longer in the repo but is [still deployed](DEVELOPMENT.md#repository-layout).
- The private ring comes from an [unpublished draft](https://tangled.org/larakin.systems/for-my/pulls/20) of the shared format, so its address could change.

## What to read next

1. [Product spec](SPEC.md): what the app must do, and why.
2. [`Recorder.swift`](../ios/Recorder/Sources/RecorderCore/Recorder.swift), then [`RunQueue.swift`](../ios/Recorder/Sources/RunSpace/RunQueue.swift): the two files where mistakes cost the most.
3. [Recording data and limits](RECORDING.md): what each reading stores, and the recorder's bounds.
4. [Sign-in README](../sign-in/README.md) and [Rune README](../rune-app/README.md), if you work on those parts.

The research notes in `docs/` are background. They record what was true when they were written.
