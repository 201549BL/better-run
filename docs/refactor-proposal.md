# Refactor proposal

Written 25 December 2026 against commit `b2d8913`. It compares the code with the four standards (structure, coding, errors, guarantees) and proposes nine steps, each a change of its own.

**Status:** carried out the same day on this branch, one commit for each step. The three decisions at the end went as proposed. The text below describes the code before that, so its paths and line numbers are old.

## Verdict

The core is sound. `ios/Recorder` already points inward, saves before it confirms, and tests against real SQLite and a fake host. The Worker is close to the standards. Neither needs a redesign.

The gaps are in three places:

- **The iPhone app layer.** `AccountModel` decides when to upload, retry and delete, and nothing can test it there.
- **The Android recorder.** Its rules are untyped JSON mixed with sensors and storage. It has no Kotlin tests, and some results differ from the iPhone's.
- **The checks.** Several can't fail, and nothing runs them automatically.

## Bugs found

"Reproduced" means I ran it in a scratch copy. "Read" means I followed the code path but didn't run it.

| # | What happens | Where | Rule | Evidence |
|---|---|---|---|---|
| 1 | iPhone: launch can wait for the account's server before Start and Resume work. On a weak signal that can take a minute | `RunModel.boot`, `AccountModel.boot` | SPEC: recording needs no internet | Read. Depends on which launch task runs first |
| 2 | iPhone: you delete a run whose upload was never confirmed, and the reply is lost. The app then uploads it again | `AccountModel.deleteRun` | L4, L5 | Reproduced |
| 3 | iPhone: one damaged `item.json` stops every upload and hides every copy on the phone | `RunQueue.items` | L5 | Reproduced |
| 4 | Android: if SQLite reports corruption, Android's default handler deletes the database. There is no backup | `RecordingStore` | L5 | Read |
| 5 | Android: one failed write stops GPS, belt and checkpoints until you tap Retry, which is in the closed drawer. The clock keeps counting | `RecordingController.acceptObservation` | errors.md, SPEC | Read |
| 6 | Android: after a crash, live distance is "Unavailable", then restarts from zero on Resume. The saved run is right | `RecordingController.recover` | L3 | Read |
| 7 | Android: a failed history read shows "No saved runs yet" | `RecordingController.publish` | L3 | Read |
| 8 | iPhone: after a reinstall you can be signed in while new runs aren't assigned to the account. They wait under Not synced | `AccountModel.owner` | L4 | Read |
| 9 | iPhone: if two apps saved the same workout privately, Delete removes one record and the run reappears | `AccountModel.deleteRun` | L6 | Read |
| 10 | iPhone: an interrupted run left open writes a new revision every 2 seconds with nothing new | `Recorder.checkpoint` | One owner per fact | Reproduced |
| 11 | iPhone: error text stays after the problem is gone, and some of it is raw system text | `RunModel:122`, `AccountModel.pendingIssue`, `AppleCapture:236` | errors.md | Read |
| 12 | iPhone: distance shows as "3,21 km" on Record and "3.21 km" in History with a Norwegian region | `RecordView:213`, `RunFormatting:19` | One rule, one place | Read |

Ruled out: live distance freezing on long runs. Reading and calculating a synthetic 4-hour run takes 0.2 s in a release build and 0.4 s in a debug build on an M5 Pro. The limit is 2 s. It hasn't been measured on the phone.

## Checks that can't fail

- **Durability model.** `coverage.json` holds hashes that match no committed version of `Recorder.swift`, `Models.swift` or `AppleCapture.swift`. The commit it names isn't in this repository. The check can only end in "mapping review required".
- **UI tests.** The full recording journey runs only in the `BetterRunSwiftUI` scheme. The default scheme, which you ship, has three short tests.
- **Save test.** It opens the first unsynced run and never clears old data, so an earlier run can make it pass.
- **Rune contract.** No test decodes what Swift or Kotlin sends. A renamed field leaves blank numbers on screen while every test passes.
- **Smaller ones.** `run-space-probe` can print ✗ and still exit 0. The laps test returns without checking anything if laps are missing.
- **No automation.** There is no CI and no single command that runs everything.

## The plan

Sizes: S is small, M is medium, L is large. Steps 1 and 2 come first. Step 5 needs step 2. The rest can move.

### 1. Fix what can cost a run (M)

Bugs 1 to 8, with a failing test first wherever the code can be tested today.

- Launch waits only for local storage. History loads in its own task.
- The queue saves "delete requested" before it calls the server, and finishes the delete later if the reply is lost.
- Unreadable queue items are skipped and reported.
- Android moves a corrupt database aside, retries failed writes from memory, rebuilds distance from saved readings, and shows a failed history read as failed.

### 2. Make the checks trustworthy (M)

- Add the four standards to `docs/standards/`, adapted as described below.
- Review the durability mapping, then update its hashes and commit.
- Run both UI suites in the default scheme, with a fresh data folder for each test.
- Fix the probe's exit code and the laps test.
- Add one command that runs the Swift, Rust and Worker checks, and run it in CI.

### 3. Move upload and delete out of `AccountModel` (L)

This is the most valuable structural change. A `RunSync` actor in `RunSpace` owns transfers, retries, deletes and expired sessions. `AccountModel` only shows its state.

- `RunQueue.Item` becomes one phase (waiting, prepared, uploaded, uploading again, deleting) instead of seven flags and optionals. Files from older builds still decode.
- `reclaim` returns why it couldn't free a recording, not just `false`.
- Sign-in state becomes one enum: not configured, signed out, expired, signed in.
- Tests use the existing fake host and cover a lost delete reply, a retry, sign-out during an upload, and an expired session.

### 4. Build the program in one place, with typed errors (M)

- One file creates the clock, store, recorder, session and sync. `RunModel` and `AccountModel` receive them.
- Each operation has one function that turns its errors into text, without a catch-all.
- File failures stop using the "secure storage" error, and a DNS outage stops saying "Check the handle".

### 5. Tidy the recorder core (M)

These files are covered by the durability model, so they change together and the full check runs once.

- Typed store errors, and an enum for why capture stopped.
- A type for event names. Metrics depend on them, and a typo compiles today.
- `retireSaved` joins the store protocol instead of being found by a cast.
- An idle interrupted run stops writing (bug 10).
- `Models.swift` splits by responsibility. The JSON date format is defined once.

### 6. Tighten the Rune contract and delete the spare UI (M)

- One message type per screen, required fields, and action names as enums on each side.
- Shared JSON samples checked by Swift and Rust, and by Kotlin after step 7.
- Delete the desktop-only pages in `view.rs`, about 500 lines that no phone shows. The preview then uses Android samples.
- Delete unused actions and fields, and the Rune account page that only appears when no server is set.

### 7. Give Android a typed recorder (L)

- Plain Kotlin types for run, state and readings. Rules and metrics no longer touch `JSONObject` or Android classes. JSON stays in the store.
- Kotlin tests use the same fixtures as Swift.
- The results then match SPEC and the iPhone: moving-time pace, time-weighted heart rate, and the last partial kilometre.

### 8. Arrange `ios/App` by feature (M)

A move-only change: `Main`, `Recording`, `History`, `RunPage`, `Account`, `Rune`, `Shared`. Then split `RecordView.swift` (980 lines) into canvas, stats, drawer and recovery, and give distance one format (bug 12).

### 9. Small Worker cleanup (S)

- Rename the two error classes to end in `Error`. Keep their tags, because clients can see them.
- Split `ClientAssertion.ts` into contract, client key and DPoP proof.
- Put the service and its layer in one class, name its spans, and take time from `Clock`.
- Only malformed proofs become a 400. Other failures get logged.

## How the standards transfer

| Standard | In this repo |
|---|---|
| Structure | Swift package targets already enforce the direction. Use feature folders in `ios/App` and the Kotlin recorder, not three rings everywhere |
| Coding | Types, parsing at the edge, comments and tests apply to every language. The Effect section applies to the Worker only |
| Errors | Applies. In Swift, `throws` already shows in the signature, so use typed errors where callers act differently |
| Guarantees | Applies unchanged |
| "One class per file" | Read as one responsibility per file |

## What I'd leave alone

- `RunMetricsCalculator`, `RunHistory` and `Workouts`: pure and well tested.
- The save, upload and token-refresh logic inside the package.
- `HeartRateCapture.kt`, `AndroidChrome.kt` and `NativeRunMap.kt`.
- Reading and converting runs from early builds, which SPEC still requires.
- More protocols around `Recorder` or `AtprotoSession`. The tests already fake what is outside.

## Decisions for you

1. **Android.** Step 7 is large. I'd do it before adding any Android feature, but not before steps 1 to 4.
2. **The `BetterRunSwiftUI` scheme.** I'd delete it in step 6, once its tests run in the default scheme.
3. **Deleting a run that two apps saved (bug 9).** I'd delete every private copy, because the dialog promises that.

## What was checked

- Every source file was read, by me or by one of three reviewers. I rechecked the findings listed here against the code.
- Baseline: 167 Swift package tests pass. The Worker's lint and typecheck are clean, and its 6 tests pass.
- Not run: UI tests, Rust tests, the Android build, the durability check, or anything on a phone.
