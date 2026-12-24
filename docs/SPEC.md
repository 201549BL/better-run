# Better Run implementation spec

Updated 27 November 2026.

Better Run records outdoor runs on an iPhone, collects heart rate from a Garmin HRM 200, and keeps the recordings available afterward. The first version focuses on reliable recording and storage. Detailed analysis can follow once the app captures useful data consistently.

Future sharing should provide richer run data for AI feedback than screenshots, without requiring an analysis service in the app.

## Confirmed requirements

- The runner always carries an iPhone and does not use a watch.
- The heart-rate monitor is a Garmin HRM 200.
- The app records runs and stores their underlying data.
- Cloudflare is the preferred backend platform.
- The experience has no ads or social features.
- Analysis is future work, rather than a prerequisite for the recorder.

The first version excludes training plans, route planning, offline map downloads, matched runs, and watch support. Nothing is analysed automatically. A map of a recorded run remains useful for reviewing the recording.

## First version experience

The initial interface has a recording screen, a run history, and a run detail screen. Distances use kilometres, pace uses minutes per kilometre, and heart rate uses beats per minute. These units are proposed defaults.

### Before a run

The recording screen shows location readiness and the heart-rate feed status. It explains missing permissions and how to pair the belt when necessary.

Starting requires location permission and a usable location fix. If the belt is unavailable, the runner can explicitly continue without heart rate. These are proposed defaults.

The HRM 200 supports Bluetooth and has both secure and open connection modes. Use its open mode for the initial compatibility test. Garmin documents this mode for compatible third-party connections. [Garmin HRM 200 pairing and setup](https://www8.garmin.com/manuals/webhelp/GUID-0051374C-9A59-48A9-9E6F-ED99E5B0EF39/EN-US/GUID-F3038D0B-4C93-4D16-A964-4247C2338F4D.html).

### During a run

The recording screen shows active duration, distance, average pace, and the latest available heart rate. It provides manual pause, resume, and finish controls. Automatic pause and manual laps are deferred.

Recording continues when the screen locks or another app moves to the foreground. Recording does not require internet access or a working sign-in Worker.

Location and heart-rate availability remain separate. A missing heart-rate feed does not stop GPS recording. A lost location fix does not stop the clock or discard heart-rate readings.

The interface distinguishes a feed that is waiting for data, receiving fresh data, or missing data. A stale reading shows as unavailable instead of appearing current. A transport connection alone does not establish that readings are arriving.

### After a run

Finishing saves the run locally before showing success. Repeated finish actions cannot create duplicate runs. A save failure keeps the recorded data recoverable and offers a retry.

History lists runs by date with distance, moving time, and average pace. It reads the runner's private space and their public records, so runs from other apps appear too. A workout that several apps saved appears once. Run details include a route trace, summary, kilometre splits, and a heart-rate chart when data exists. The final partial kilometre appears separately. Missing map tiles do not block access to recorded data.

Every run uses the same detail page, whichever app saved it. Totals, splits, and the route preview come from the shared activity record. The track file attached to it adds charts and best efforts. The app reads `.fit`, `.gpx`, and `.tcx`. The page leaves out anything the run does not have. Reviewing a run before saving reads the same record and file that will be uploaded, and the runner can export the file.

After confirmation, deleting a saved run removes it and its track from the runner's private space, the phone and History. The app never changes public records.

Runs whose recording is only on the phone stay out of the main History list. One **Not synced** row in History and Account opens them, with full run details, and shows whether each is uploading, needs a retry, or isn't in an account yet. After sign-in, the app offers to add the runs recorded without an account. It never adds them by itself.

Each run shows whether its cloud copy is pending, complete, or needs a retry. After a confirmed upload the phone keeps the `.fit` file in place of the recording, and History can show it offline or signed out.

History combines the runs in the account with the copies on the phone. A run on the phone that the account has no record of is marked **Only on this iPhone**, and the runner can upload it again or delete it. The app never uploads it again by itself, because the runner may have deleted the run from another device.

## Recording states and recovery

Recording state is independent of upload state.

| State | Meaning | Allowed next action |
| --- | --- | --- |
| Ready | No unfinished run exists. | Start a run. |
| Recording | The app collects data for one run. | Pause or finish. |
| Paused | The run exists, but active duration is stopped. | Resume or finish. |
| Saving | The app commits the completed run locally. | Complete the save or retry a failed save. |
| Saved | The completed run is available in history. | Review the run. |
| Interrupted | An unfinished run needs recovery after an interruption. | Resume, save the recorded portion, or explicitly discard it. |

Only one unfinished run exists at a time. Start, pause, resume, finish, interruption, and recovery events retain their timestamps.

Persist each state transition before confirming the action. Delivered sensor data must reach durable local storage throughout the run. The proposed maximum uncommitted interval is five seconds, subject to verification on the actual phone.

Commit timing checkpoints with the samples and recording state. Each checkpoint includes a UTC timestamp and cumulative active duration measured with the monotonic clock. Checkpoint frequency follows the same five-second target, even when sensors deliver no readings.

After a crash, use platform workout recovery where available and reconcile it with the local recording. Never assume that GPS or heart rate continued through an interruption. A recovered run marks intervals without observations as gaps.

For an unexpected interruption, stop the recovered active interval at the last committed timing checkpoint unless platform recovery establishes a later boundary. Do not infer interruption timing from sensor gaps. Resuming opens a new active interval. Saving the recorded portion without resuming uses the recovery boundary as the run's end, rather than the time the app reopened.

Force quitting, restarting the phone, and an exhausted battery do not guarantee continued recording. On reopening, the app recovers the committed portion. An interrupted run remains available until the runner resumes, saves, or explicitly discards it.

## Stored data and metric definitions

The app retains original observations separately from calculated results.

| Record | Required information |
| --- | --- |
| Run | Stable identifier, start timestamp, end timestamp when finished, local date offset, recording state, app version, and data format version. |
| Location sample | Run identifier, observation timestamp, coordinates, available accuracy, and available altitude, speed, and source information. |
| Heart-rate sample | Run identifier, observation timestamp or interval, heart rate, and available device or source information. |
| Recording event | Run identifier, event type, timestamp, and relevant interruption or sensor status. |
| Timing checkpoint | Run identifier, checkpoint timestamp, recording state, and cumulative active duration. |
| Calculated result | Distance, elapsed duration, active duration, average pace, splits, available heart-rate statistics, and calculation version. |
| Upload record | Run identifier, upload state, content checksum, and last failure when present. |

GPS and heart-rate readings are independent streams. They can arrive at different rates or in batches. Preserve sensor observation timestamps when supplied. The standard Bluetooth heart-rate measurement has no sensor timestamp; for that source, store the phone's callback receipt time with explicit receipt-time provenance and preserve the original packet. Do not present that time as a sensor measurement timestamp. Do not invent a heart-rate reading for every GPS point. [Bluetooth Heart Rate Service specification](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/HRS_v1.0/out/en/index-en.html).

Keep malformed packets and contact-unavailable packets as raw evidence without a usable BPM value. A packet count is not a count of usable heart-rate readings. Unknown contact support does not invalidate an otherwise valid reading. New Bluetooth runs use data format 2; existing format-1 recordings remain readable with their original provenance.

The following rules define calculated results:

- Elapsed duration spans the run's start and finish, including pauses.
- Active duration excludes manual pauses and intervals when recording was interrupted.
- Distance uses accepted GPS samples within active recording segments. It does not bridge pauses or known location gaps.
- Preserve original GPS values even when a distance calculation rejects an inaccurate point. Filtering rules and gap thresholds belong to the versioned calculation.
- Average pace equals active duration divided by accepted distance. Once the run is finished it uses moving time instead, as the shared format defines. Show it as unavailable when distance cannot support a meaningful result.
- Kilometre splits use the same accepted distance and active duration as the summary. Finished runs show each split's moving time.
- Retain any samples delivered during a manual pause, but exclude them from active-run results.
- Missing heart-rate readings are absent data. Do not replace them with zero or extend the last reading across a known gap.
- Heart-rate averages account for the duration represented by valid readings and exclude pauses and gaps. Keep the sampling and gap policy in the calculation version.

Use UTC timestamps for storage and preserve the run's local date offset for display. Use a monotonic clock for live duration so a wall-clock adjustment does not change the displayed run time. Recovery records preserve the active intervals needed to recalculate duration.

## Implementation defaults

| Part | Proposed choice | Responsibility |
| --- | --- | --- |
| iPhone interface | SwiftUI with embedded Rune views. | SwiftUI provides native navigation, recording controls, history, and account workflows. Rune draws the compact recording metrics, expanded splits, and unconfigured account status. |
| Android interface | Rune with an Android host. | Rune draws recording controls and stats, history, and run review. Android provides navigation, the map, permissions, and file export. |
| Platform workout integration | Optional HealthKit workout sessions. | Apple Health workout and supported recovery; local recording remains authoritative. |
| Route capture | Core Location. | Timestamped location observations during the workout. |
| Heart-rate capture | Direct Core Bluetooth, service `180D` and characteristic `2A37`. | Raw packets from one selected HRM 200, with explicit phone-receipt timing. |
| Local persistence | SQLite with transactions. | Recoverable run state, samples, events, and upload records. |
| Recorded route map | MapKit. | Display of an existing route. |
| Account | AT Protocol OAuth. | Sign-in with the runner's own account. Keys and tokens stay on the device. |
| Cloud runs | A private ring in the runner's PDS. | One shared-format activity with a `.fit` file for each run. |
| Sign-in Worker | Effect on Cloudflare Workers. | Signs the client assertions that sign-in needs. It never receives tokens or runs. |

The minimum is iOS 26, which provides the iPhone workout APIs presented at WWDC25. Apple's workout APIs include paired heart-rate sensor ingestion and workout crash recovery. [Apple iPhone workout APIs](https://developer.apple.com/videos/play/wwdc2025/322/).

The unlocked 60-second device experiment returned no live or stored HR through the tested HealthKit path. The direct Bluetooth diagnostic then produced increasing packets and BPM on a physical iPhone. Use direct Bluetooth as the authoritative HR source. HealthKit provides optional workout lifecycle and recovery, without HR reads or a second live HR stream. Platform authorization or recovery must not block local GPS/Bluetooth recording, Save, Resume, or Inspect.

The local database is the app's primary recording store until an upload is confirmed. After that, the `.fit` file stays on the phone. HealthKit integration and cloud upload cannot be the only place the run exists. Local storage must remain writable while the phone is locked during a workout.

Use the `cf` CLI for the Worker, following the working agreement.

## Cloud storage behavior

Cloud sync follows a successful local save. Each run retains its identifier across retries.

Each run is one [`space.for-my.activity`](https://www.for-my.space/docs/lexicon) record with one `.fit` file attached. Better Run has no format of its own in the account, so any app can read all of a run. The record holds the totals, kilometre splits, a simplified route, and the SHA-256 of the file.

- Time without GPS counts as moving time, because nothing shows that the runner stood still.
- The record key comes from the clock when the upload is prepared, and stays the same across retries.
- Before creating a record, the app looks for the same workout in the private space by the [format's rules](https://www.for-my.space/docs/conventions). If another app saved it first, the app creates no second record and keeps its own file on the phone.
- The app marks a run synced after it reads back the record and an identical file. It then removes the local recording, unless the clock changed during the run and the file could not hold all of it.
- Different data under an existing key is a conflict. The app never overwrites it.

A `.fit` file does not hold raw Bluetooth packets, rejected GPS fixes, vertical GPS accuracy, or phone receipt times. These exist only on the phone, until the upload is confirmed.

The first builds stored a compressed recording in `app.better-run.recording` beside each activity. The app still reads and deletes these, and shows them like any other run. It no longer writes them. Uploading such a run again saves it as one record with a `.fit` file, and `run-space-probe convert` does the same for every such run in an account.

The app keeps pending uploads after restart. It retries when execution and connectivity permit, and offers a manual retry. iOS background scheduling is not a promise of immediate upload after the app closes.

Runs go from the phone straight to the runner's PDS, authorized by tokens bound to a key on that phone. Both are stored in iPhone Keychain, and the key is in the Secure Enclave. The PDS operator can read private runs, because spaces are access-controlled and not end-to-end encrypted. Recording and the copies on the phone work while signed out.

The PDS sets the size limit, 5 MB by default. A four-hour run takes about 0.3 MB. The app checks each downloaded file against its content ID before showing it. Signing out leaves runs in the account. The [sign-in README](../sign-in/README.md) describes the Worker and its deployment.

## Future sharing and analysis

Later work can add a run report through the iPhone share sheet. The report can include the run summary, splits, heart-rate coverage and chart, and an optional session goal or note.

The runner chooses when and where to share. Recording and syncing never automatically send data to Claude or another AI provider.

The runner can export each run as a `.fit` file, so future analysis does not depend on screenshots. Automated grading, training recommendations, historical Strava imports, and third-party service integrations remain separate work.

## Acceptance checks

These checks define required outcomes. They are not claims about an existing implementation.

| Scenario | Required outcome |
| --- | --- |
| Start without location access. | Explain the requirement and keep the app ready until permission is available. |
| Start without the belt. | Explain the missing heart-rate feed and permit an explicit GPS-only run. |
| Record outdoors with the screen locked for at least 30 minutes. | Preserve timestamps, GPS, heart-rate coverage, and recording state. Reopen the recording successfully. |
| Record without internet, with Bluetooth and location enabled. | Record and save locally. Leave cloud upload pending. |
| Pause, move, and resume. | Exclude the pause from active duration and distance. Do not bridge the paused route segment. |
| Disconnect the belt and reconnect it. | Continue the run, mark the heart-rate gap, and append new readings to the same run. |
| Disable Bluetooth during a run. | Keep GPS recording, show missing heart rate, and recover readings after Bluetooth returns when the sensor becomes available. |
| Lose and regain a GPS fix. | Keep the clock and heart-rate data. Do not count a fabricated route across the known gap. |
| Terminate during recording or saving, then reopen much later. | Recover committed data without duplicates. Exclude time after the last timing checkpoint unless platform recovery establishes a later boundary. Verify the proposed five-second persistence bound for data already delivered to the app. |
| Fail a local write. | Report the failure, retain recoverable data, and never show a successful save prematurely. |
| Upload repeatedly, including a failure between the file and the record. | Produce one complete cloud run and retain the local copy. |
| Download a synced run. | Verify the file and draw the same route, splits, and charts as the review. |
| Open a run from another app. | Show it on the same page, with charts if it has a `.fit`, `.gpx`, or `.tcx` file. |
| Review a run with missing heart rate or unavailable map tiles. | Show the available data and clearly indicate the missing portion. |

Use focused automated checks for state transitions, metric calculations, recovery, and upload retries. Use the actual iPhone and HRM 200 for background recording and sensor behavior.

## Open decisions

- Device compatibility and signed installation are confirmed on a physical iPhone running iOS 26. An indoor trial kept about 33 minutes of GPS and HRM 200 data. Outdoor route quality, deliberate belt reconnection and battery use are still unmeasured.
- Direct Bluetooth is the chosen HRM 200 capture path. Filtering and gap thresholds live in the versioned metrics calculator, pending outdoor calibration.
- Choose personal installation and signing before routine use. TestFlight is a beta distribution option, not a permanent build installation.
- Set a minimum acceptable battery life and sensor coverage after the first measured outdoor trial.
