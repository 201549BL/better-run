# Better Run on iPhone

`App/` holds the screens, sensors and platform code. `Recorder/` is a Swift package with the rules, storage, account client and uploads. [Structure](../docs/standards/structure.md) says what goes where.

## Build and test

You need Xcode 27.3 and XcodeGen. The everyday checks also test the other parts, so they need Node and the [pinned Rune and Rust setup](../rune-app/README.md). Run them from the repository root before every push:

```sh
./scripts/check.sh
```

`check.sh` explains its parts at the top. Three slower ones run only when you name them: `durability`, `ui` and `android`. For the UI tests, boot a simulator that nothing else uses:

```sh
SIM_UDID=<simulator> ./scripts/check.sh ui
```

The UI tests don't sign in, because sign-in needs a Worker on a public HTTPS address.

After you change `project.yml` or add a file, run `xcodegen generate` here and commit the Xcode project.

Before you change how a run is recorded or saved, read the [recording-durability skill](../.agents/skills/recording-durability/SKILL.md).

## Install on a phone

In Xcode, select the BetterRun scheme and your development team. From this folder in a terminal, `xcrun devicectl list devices` shows the phone's ID:

```sh
xcodebuild -scheme BetterRun -configuration Release -destination generic/platform=iOS -derivedDataPath .build/device DEVELOPMENT_TEAM=<team> CODE_SIGN_STYLE=Automatic build
xcrun devicectl device install app --device <phone> .build/device/Build/Products/Release-iphoneos/BetterRun.app
```

Installing stops the app, so first make sure that no run is being recorded. During a run, `recordings.sqlite-wal` changes every few seconds:

```sh
xcrun devicectl device info files --device <phone> --domain-type appDataContainer --domain-identifier no.eirikbjorndal.BetterRun | grep recordings.sqlite-wal
```

## Try it on a phone

A simulator can't show how recording behaves in a pocket.

1. Put the belt in open mode and wear it. In **Record**, tap **Heart rate**, then **Find heart-rate belts**, and connect it.
2. Wait for GPS and the belt, then tap **Start**. Lock the screen and run.
3. Turn the belt off for a while, and pause once. GPS must continue, and the paused part must not count.
4. Tap **Finish**, check the route, splits and heart rate, and tap **Save**. **Recording diagnostics**, in the recording screen’s **…** menu, shows how late readings were saved.

To take the raw data off the phone, export it as JSON from **Recording diagnostics**. A copy of `recordings.sqlite` misses everything still in the files beside it.
