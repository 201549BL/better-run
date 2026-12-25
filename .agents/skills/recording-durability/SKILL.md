---
name: recording-durability
description: Check Better Run's local-save durability when changing Recorder finish, retry, ingestion or checkpoints, CaptureDeliveryQueue draining, SQLite commits, or the native stop fence. Use for the recording save boundary, not Cloudflare sync or iPhone sensor acceptance tests.
---

# Recording durability

**Promise.** A visible saved run has a durable saved state and contains every eligible observation accepted into its capture queue before the stop fence.

**Harm.** A false Save can lose a runner's GPS and heart-rate evidence after the app closes.

## Run the check

From the `ios/` directory, run:

```sh
python3 scripts/check-recording-durability.py
```

The command checks the bounded TLA+ model, confirms that nonempty successful Save and fault/retry Save are reachable, and runs controlled schedules against the actual Swift `Recorder`, `CaptureDeliveryQueue` and `SQLiteStore`. It uses fresh scratch sources and real temporary SQLite files. It writes logs and `summary.json` under ignored `.audit/recording-durability/`.

Tool versions and the TLC download checksum are pinned in `formal/recording-durability/toolchain.json`. The tested tools are Swift 6.4.4, TLA+ tools 1.7.4 with TLC 2.19, and Temurin Java 25.0.5+8-LTS. Python 3.9 or newer is required. The runner finds the pinned Java installation through mise or accepts its executable through `JAVA`. It accepts a checksum-matching TLC jar through `TLA2TOOLS`, otherwise finds or downloads it into a user cache. An unavailable or mismatched tool is an incomplete check, not a recording defect. Installing these tools does not require changing the project's global Java selection.

Read every TLA+ result using the pstack `/statechart` skill and its current instructions. This includes the expected reachability and mutation counterexamples. The model, full configuration, illustrative chart configuration and view module are under `formal/recording-durability/`. Do not treat the smaller chart configuration as the full check.

## Interpret the result

Read `summary.json` and the named failing log; an exit code alone is not a counterexample. A missing report, traceback or interrupted command is an incomplete check.

| Exit | Meaning | Action |
| --- | --- | --- |
| 0 | `PASS` | The model bounds and controlled implementation checks passed with the recorded source mapping. |
| 1 | `COUNTEREXAMPLE` | Read the failing invariant or Swift assertion and replay its steps against the covered code. |
| 2 | `INCOMPLETE_CHECK` or `TOOL_ERROR` | Resolve the failed tool, compile, timeout or negative-control setup. Do not report a pass or a product defect from this alone. |
| 3 | `MODEL_MAPPING_REVIEW_REQUIRED` | Covered source differs from the recorded mapping. Review that mapping before claiming formal coverage, even if the semantic checks passed. |

The runner still executes semantic Swift checks when source hashes differ. A hash mismatch is a maintenance signal, not evidence that the safety property broke. The two `reach-*` checks intentionally find counterexamples to statements that deny successful nonempty Save; their expected failures demonstrate that the main invariant is not passing only because useful Save is unreachable.

For a TLA+ counterexample, describe the shortest path in the code's words. If the same path cannot occur in the implementation, treat the model or its assumptions as suspect. Correct the correspondence rather than weakening `SavedMeansDurable` until it passes. Report an implementation counterexample as a finding. This skill does not authorize product-code changes.

## Check the checker

When changing this model, runner, schedule suite or its fixtures, run:

```sh
python3 scripts/check-recording-durability.py --self-test
```

This must produce model counterexamples and compiled real-Swift assertion failures for both scratch mutations, then pass the unchanged implementation again:

- Omit the awaited driver drain from `Recorder.finish`. A run can reach saved while queued GPS and HR observations are absent from SQLite. The witness must fail `SAVE_DURABILITY_EVIDENCE` assertions.
- Publish the candidate run before `store.commit` returns. A failed saved-state transaction can leave a visible saved state over a durable saving state. The witness must fail `SAVE_DURABILITY_STATE` assertions.

The runner mutates isolated source copies. A compiler failure, timeout or source-hash mismatch does not count as catching either bug.

To evaluate a separate scratch product tree, pass its root through `--source-root`. The runner uses that tree's actual product code and the check's canonical schedule suite. `--output` accepts a new directory for retained logs and builds. Restore a scratch mutation and rerun the normal command to confirm that the result returns to its baseline.

## Coverage and bounds

**Source sync commit:** `b2d891345b8d4feba8314848ce5b98e9f46a77a2`.

Paths below are relative to `ios/`. `formal/recording-durability/coverage.json` records hashes, functions, action mapping and exclusions. The covered source is:

| File | Covered boundary |
| --- | --- |
| `Recorder/Sources/RecorderCore/Recorder.swift` | `finish`, `prepareReview`, `closeRecording`, `resume`, `discard`, `retry`, `checkpoint`, `ingest`, `transition`, `persist`. |
| `Recorder/Sources/RecorderCore/CaptureDeliveryQueue.swift` | `enqueue`, task chaining, `drain`, transfer and retirement. |
| `Recorder/Sources/SQLiteRecordingStore/SQLiteStore.swift` | Atomic `commit` and committed `inspect`. |
| `Recorder/Sources/RecorderCore/Observations.swift` | Observation identity. |
| `Recorder/Sources/RecorderCore/CaptureDriver.swift` | The driver contract. |
| `Recorder/Sources/RecorderCore/RecordingStore.swift` | The store contract. |
| `App/Recording/AppleCapture.swift` | Source-reviewed acceptance, stop fence and drain assumptions. The Swift suite does not operate native sensors. |

The full model covers one started generation, at most three distinct eligible observation IDs, pending capacity two, two callbacks of at most two observations each, two normal drain invocations, one failed commit, and two finish attempts. It keeps queued, copied in-flight, recorder-pending and durable ownership separate. Ingest, checkpoint and queue retirement are separate steps. SQLite commit and the synchronous Recorder update are indivisible. Normal drains can retire evidence into pending memory; only a successful commit makes it durable.

The implementation suite exercises 38 generated schedules and three targeted cases using two small GPS and Bluetooth HR batches. It controls public stop/drain boundaries, timer checkpoints, write failures, retry and reopen. It compares saved IDs, packet bytes, receipt timestamps, cursor and cutoff. It does not enumerate every Swift executor interleaving or establish a mechanically proved refinement from Swift to TLA+.

## Assumptions and exclusions

- Modeled evidence has the current generation and selected source, valid coordinates, stable identity and timestamps inside the frozen recording window. A Bluetooth HR timestamp is its phone receipt time. A pre-fence HR callback received after the cutoff is not automatically eligible; delayed GPS can retain an earlier eligible sensor timestamp.
- Native enqueue accepts nonempty callbacks. Cursor-only public queue calls are outside this scope. Duplicate retry submissions retain the same identity and evidence.
- The model assumes the source-reviewed stop fence and serialized delivery-task chain, atomic SQLite transactions and no wall-clock discontinuity. It checks safety without fairness or eventual-success claims.
- This does not prove iOS callback delivery, locked-screen execution, radio reliability, HealthKit, filesystem behavior below SQLite's commit contract, five-second deadlines, route accuracy or battery life.
- Process termination before saved can lose uncommitted memory. That loss is outside this promise. The real-code checks reopen successfully saved data.
- Capacity two is a model bound, not proof for every queue size or the production 10,000-observation limit. Oversized prefix splitting remains covered by separate `OversizedDeliveryTests` examples, not this formal claim.

## Maintain the correspondence

When a covered file changes, inspect its diff against the sync commit and check each mapped atomic step, await boundary, eligibility rule and ownership transfer. Also review this skill when changing the model, runner, manifest or schedule fixtures.

If intended behavior changed, update the model and implementation schedules, then run the normal command, self-test and `/statechart` interpretation. Keep the original safety promise unless the user explicitly changes the requirement. Do not silence a current-code failure by shrinking the bounds or removing actions.

Only after confirming that the model describes the new covered code, advance `syncCommit` and the reviewed `sha256` entries in `coverage.json`, and update this skill's source sync commit. Documentation-only commits need no new sync commit when the covered source is identical. Use pstack `/maintain-formal-verification-skill` to reconcile changes that were made without this review.
