# Recording data and limits

This page describes what the recorder stores for each reading, where it stores it, and the bounds it works within. To build the app or run a trial, see [Develop Better Run](DEVELOPMENT.md).

## Readings

GPS readings keep their source timestamps. Standard Bluetooth heart-rate packets carry no sensor timestamp, so each one is stamped with the time the phone received it.

Each heart-rate notification keeps:

- The original packet bytes
- The source peripheral's identity
- The receipt time in UTC
- The monotonic uptime and its clock epoch

Identical packets stay separate notifications. Malformed packets, zero BPM, and packets that report no skin contact are kept without a usable BPM value. Optional fields stay available for later analysis. The packet layout follows the [Bluetooth Heart Rate Service specification](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/HRS_v1.0/out/en/index-en.html).

## Format versions

New runs use format 2. A Bluetooth reading has the `bluetoothReceipt` tag and its original packet in base64. It has no invented HealthKit sample UUID or measurement timestamp. Format-1 HealthKit readings keep their real UUIDs and intervals when decoded and exported. Older app builds can't be assumed to read the new Bluetooth records.

## Storage on the phone

The store is `Library/Application Support/Recordings/recordings.sqlite`, with its WAL and shared-memory files beside it. The directory and files use complete-until-first-user-authentication protection. Writes while the phone is locked still need checking on the phone. To get a copy of the data, use the JSON export of the current run in Diagnostics, which is transaction-consistent, instead of copying a live database without its WAL.

## Limits

- **Durability target.** The target is a checkpoint every two seconds, with delivered data durable within five seconds. iOS scheduling and storage faults can miss it, and **Diagnostics** reports the measured delays. Data still in memory can't survive the app being killed.
- **Restoration.** The app doesn't yet restore itself after iOS ends the process during Bluetooth use. Recovery needs you to reopen the app and choose an action.
- **Queue bounds.** The native queue stops capture at 1,000 queued readings or 1 MiB of packet bytes, and keeps the whole callback that crosses the limit. The recorder caps pending readings at 10,000. Oversized callbacks are split into bounded chunks, and the cursor moves only after all of their readings are committed. A failed batch stays available for retry, and the save stays incomplete until the batch commits.
- **Heart-rate freshness.** Freshness uses receipt uptime within one clock epoch. A reading older than ten seconds no longer shows as live. That threshold is provisional. A disconnect or an unusable packet clears the live BPM at once.
- **Gaps.** When sensor timing is ambiguous, the affected coverage is withheld. Results leave out pauses and keep gaps. Missing evidence shows as unavailable.
- **Maps.** Better Run draws GPS routes on MapKit maps. Map imagery may need a connection. Recorded GPS data remains available if map tiles fail to load.
