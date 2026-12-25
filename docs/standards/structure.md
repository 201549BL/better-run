# Structure

Where code goes, and what may import what.

**Dependencies point inward.** The rules sit in the middle and don't know how they are stored, sent or shown. Code that talks to the outside world depends on the rules, never the other way round. That lets the same rules run on a phone, on a laptop and in a test.

## The parts

| Part | Holds | May depend on |
| --- | --- | --- |
| `ios/Recorder`: `RecorderCore` | The recording rules, models and metrics, and the protocols for storage, sensors and time | Foundation only |
| `ios/Recorder`: `SQLiteRecordingStore`, `TrackFiles`, `Atproto` | Storage, track files, and the account's network protocol | `RecorderCore` where they need its models |
| `ios/Recorder`: `RunSpace` | A runner's runs in their account: the queue, uploads, deletes and history | The targets above |
| `ios/App` | Screens, sensors and the platform | Every library target |
| `rune-app/android`, `recorder/` | The Android recorder's rules, models and metrics | Plain Kotlin only: no `android.*`, no `org.json` |
| `rune-app/android`, `json/` | Reading and writing JSON | Plain Kotlin only |
| `rune-app/android`, `screens/` | The messages to and from Rune, and which screen shows | `json/` and `recorder/`, and otherwise plain Kotlin |
| `rune-app/android`, the rest | Android's sensors, storage, service and activity | The three above |
| `rune-app/src` | The Rune screens. They draw what a host sends and send actions back | Rune |
| `sign-in` | The Worker that signs client assertions | Effect |

- An app never imports another app. The iPhone, Android and Rune code share samples and fixtures, not code.
- `Package.swift` enforces the direction inside `ios/Recorder`. Add a target dependency only when it points inward.
- A type two features need moves to the target or folder below both.

## Inside an app

Use one folder per feature, named after what it does. `ios/App` has `Main`, `Recording`, `History`, `RunPage`, `Account`, `Rune` and `Shared`.

- **`Main` puts the program together.** One file creates the clock, store, recorder, session and sync, and hands them out. Nothing else creates them.
- **Screens and their models show state and start actions.** Decisions that can cost a runner their data belong in `ios/Recorder`, where they can be tested.
- **Declare a protocol where the rules need the outside world:** storage, sensors, the network, time. Don't declare one around our own logic.
- Each stored file and table has one owner. Only that type writes to it.
- A file has one responsibility and is named after its main type. Small types that only make sense together can share it.

## Keep it true

- If a tool can check a rule, let the tool check it. Run `./scripts/check.sh` before every push.
- Test each check with code it must reject, and code it must accept.
- An exception names its reason where it's made.
