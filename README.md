# Better Run

Better Run is my personal replacement for Strava. I only need two things from a running app: record my runs, and keep them where an AI agent can read them for coaching.

The iPhone app records each run with the phone's GPS and a Bluetooth heart-rate belt. It saves every reading on the phone as it comes in, so a locked screen, lost signal, dropped belt, or crash doesn't lose what has been recorded. Finished runs back up to a private space in my own AT Protocol account, each as one record in a [shared format](https://www.for-my.space/docs/lexicon) with a `.fit` file attached. Any app I allow can read them, and I can export any run and give it to an agent.

The iPhone app is SwiftUI, with two small parts drawn by Rune. The Android app uses Rune views with Android navigation and supports local recording, recovery, history, and JSON export. Both are moving to native screens, so new ones are built in Swift and Kotlin.

## What it does on iPhone

- **Record.** Pick your heart-rate belt, wait for GPS, and tap **Start**. If the belt isn't working, you can run with GPS only. Losing GPS doesn't stop the clock.
- **Recover.** If the app is interrupted mid-run, you can resume, keep what was recorded, or discard it.
- **Save.** A finished run waits on the phone until the backup is confirmed. If you're offline, it tries again later.
- **Review.** **History** shows each run's route, kilometre splits, pace, and heart rate. Runs that other apps saved to your account appear too. Open a run to export its track file, or to remove it from your private runs.
- **Account.** Sign in with a Bluesky or other AT Protocol account. Your runs are stored in that account, not on a Better Run server.

## What it doesn't do

- It has no ads, social features, training plans or automatic analysis.
- It never sends a run to an AI service by itself. I choose when to share one.
- It never changes public records in the account, whichever app wrote them.
- It never puts a run back in the account by itself, because I may have deleted it from another device.

## Status

Better Run is in personal testing. A 33-minute indoor trial with the phone locked and offline kept its GPS and heart-rate data. An earlier build signed in and saved one run with a real account. Backup in the current `.fit` format has only been tested against a stand-in server. Outdoor route quality, belt reconnection, and battery use haven't been tested yet.

Before the app is given to anyone else, check whether the licence of Garmin's FIT SDK allows it.

## How it works

```mermaid
flowchart LR
  gps["Phone GPS"] --> app["Better Run<br/>on iPhone or Android"]
  belt["Heart-rate belt"] --> app
  app <--> db[("Recordings<br/>on the phone")]
  app -- iPhone backup --> pds["Private space in the<br/>runner's own account"]
  app -- sign-in only --> worker["Sign-in Worker<br/>on Cloudflare"]
```

The phone does all the recording and works without a connection. Runs go straight from the phone to the runner's account. The Worker on Cloudflare vouches for the app during sign-in and never sees tokens or runs.

## Learn more

- [Standards](docs/standards/README.md): how the code is written and what it must always get right. Read these first.
- [iPhone app](ios/README.md): building, testing, and trying it on a phone.
- [Rune and Android](rune-app/README.md): desktop development and mobile builds.
- [Sign-in](sign-in/README.md): the Worker behind AT Protocol sign-in.

`docs/` holds only the standards. The code and its tests say what the app does, and each part has its own README.
