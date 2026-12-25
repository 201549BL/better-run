# Better Run on iPhone

`App/` holds the screens, sensors and platform code. `Recorder/` is a Swift package with the rules, storage, account client and uploads. [Structure](../docs/standards/structure.md) says what goes where.

## Build and test

You need Xcode 27.3, XcodeGen, Node, and the [pinned Rune and Rust setup](../rune-app/README.md). Run the everyday checks from the repository root before every push:

```sh
./scripts/check.sh
```

`check.sh` explains its parts at the top. Three slower ones run only when you name them: `durability`, `ui` and `android`. For the UI tests, boot a simulator that nothing else uses:

```sh
SIM_UDID=<simulator> ./scripts/check.sh ui
```

The UI tests don't sign in, because sign-in needs a Worker on a public HTTPS address.

After you change `project.yml` or add a file, run `xcodegen generate` here and commit the Xcode project. To install on a phone, select the BetterRun scheme and your development team in Xcode.

Before you change how a run is recorded or saved, read the [recording-durability skill](../.agents/skills/recording-durability/SKILL.md).

## Try it on a phone

A simulator can't show how recording behaves in a pocket.

1. Put the belt in open mode and wear it. In **Record**, drag up the drawer, tap **Find heart-rate belts** and connect it.
2. Wait for GPS and the belt, then tap **Start**. Lock the screen and run.
3. Turn the belt off for a while, and pause once. GPS must continue, and the paused part must not count.
4. Tap **Finish**, check the route, splits and heart rate, and tap **Save**. **Diagnostics**, on the recording screen, shows how late readings were saved.

To take the raw data off the phone, export it as JSON from **Diagnostics**. A copy of `recordings.sqlite` misses everything still in the files beside it.
