# Better Run

Better Run is my personal replacement for Strava. I only need two things from a running app: record my runs, and keep them where an AI agent can read them for coaching.

The iPhone app records each run with the phone's GPS and a Bluetooth heart-rate belt. It saves every reading on the phone as it comes in, so a locked screen, lost signal, dropped belt, or crash doesn't lose what has been recorded. Finished runs back up to a private space in my own AT Protocol account, each as one record in a [shared format](https://www.for-my.space/docs/lexicon) with a `.fit` file attached. Any app I allow can read them, and I can export any run and give it to an agent.

Rune is the default mobile build for Better Run. The iPhone app embeds Rune in its SwiftUI interface. The Android app uses Rune views with Android navigation and supports local recording, recovery, history, and JSON export.

## What it does on iPhone

- **Record.** Pick your heart-rate belt, wait for GPS, and tap **Start**. If the belt isn't working, you can run with GPS only. Losing GPS doesn't stop the clock.
- **Recover.** If the app is interrupted mid-run, you can resume, keep what was recorded, or discard it.
- **Save.** A finished run waits on the phone until the backup is confirmed. If you're offline, it tries again later.
- **Review.** **History** shows each run's route, kilometre splits, pace, and heart rate. Runs that other apps saved to your account appear too. Open a run to export its track file, or to remove it from your private runs.
- **Account.** Sign in with a Bluesky or other AT Protocol account. Your runs are stored in that account, not on a Better Run server.

## Status

Better Run is in personal testing. A 33-minute indoor trial with the phone locked and offline kept its GPS and heart-rate data. An earlier build signed in and saved one run with a real account. Backup in the current `.fit` format has only been tested against a stand-in server. Outdoor route quality, belt reconnection, and battery use haven't been tested yet.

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

- [Onboarding for developers](docs/ONBOARDING.md): architecture, project structure, terms and the rules to keep.
- [Product spec](docs/SPEC.md): what the app must do and why.
- [Develop Better Run](docs/DEVELOPMENT.md): architecture, building, testing, and running a trial on a phone.
- [Recording data and limits](docs/RECORDING.md): what each reading stores and the recorder's bounds.
- [Sign-in README](sign-in/README.md): the Worker behind AT Protocol sign-in.
- [Rune app setup](rune-app/README.md) for desktop development and mobile builds.
