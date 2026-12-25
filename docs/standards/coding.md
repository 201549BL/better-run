# Coding

Tools check what they can. The rest is checked in review. The Effect section applies only to `sign-in`.

## Types

Know where a value came from, and keep what you know about it.

- **Parse outside data once, where it enters.** Files, database rows, network responses, Bluetooth packets and messages between a host and Rune are untrusted. Decode them into a type at the boundary and pass the typed value inward.
- **Don't parse twice.** Code inside the boundary takes the typed value. It doesn't check it again.
- **Don't widen a known type.** No `Any`, `JSONObject`, `serde_json::Value` or `unknown` for a value whose type you already have.
- **Don't cast or force.** No `as!`, `try!` or `!` in app code, no `!!` in Kotlin, no `unwrap()` on outside data in Rust, and no `as T` in TypeScript.
- **Make wrong states impossible.** Use an enum with values instead of several booleans and optionals, and match it exhaustively. A `default` or `else` hides the next case someone adds.
- **Saved data outlives the code.** A type that is stored must still read what every earlier build wrote. Keep a sample of each old form in the tests.

```swift
// Wrong: nothing stops an item from being done, deleted and uploading at once.
var isDone = false
var isDeleted: Bool?

// Right: it is always in exactly one phase.
var phase: Phase
```

If a platform type really can't express what you know, do it in the smallest possible place and say why:

```swift
// SAFETY: HealthKit calls this on its own queue, and the value is only read there.
```

Tests may force a value, because a wrong one fails the test.

## Code

- Keep calculations as plain functions. Keep I/O at the edges.
- Subtract before adding. Delete the old path in the same change that replaces it.
- One thing has one name. Use the word the code already has for it.
- Comment what the code can't show: a reason, a limit, an invariant, a surprising side effect. Don't restate the signature.

## Effect

- Name each service method's span: `Effect.fn("ClientAssertions.sign")`.
- Get dependencies by yielding the service. Pass request data as arguments.
- Put a service's interface and its layer in one class.
- Run effects, choose layers and read the environment only in `main.ts`.
- Take time from `Clock` and settings from `Config`, so tests can control them.
- Effect differs from what a model remembers. Read the installed source in `node_modules` before using an API you aren't sure of.

## Tests

- **Test behavior through the public interface.** Don't test private helpers.
- **Replace what's outside, never our own logic.** Run our storage code on real SQLite, and fake the account's server at its transport.
- **Try the case that must fail** as well as the one that must work.
- Both phones use the same recorded runs and expect the same results.
- Control time with a test clock. Don't sleep.
