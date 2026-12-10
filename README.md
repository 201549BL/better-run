# Better Run

Better Run is my personal replacement for Strava. I only need two things from a running app: record my runs, and keep them where an AI agent can read them for coaching.

The iPhone app records each run with the phone's GPS and a Bluetooth heart-rate belt. It saves every reading on the phone as it comes in, so a locked screen, lost signal, dropped belt, or crash doesn't lose what has been recorded. Finished runs back up to a private backend with every reading intact. Today the agent is a coach in the app that gives feedback on a run when I ask. I can also download any run's full JSON recording and give it to another agent.

Rune is the default mobile build for Better Run. The iPhone app embeds Rune in its SwiftUI interface. The Android app uses Rune views with Android navigation and supports local recording, recovery, history, and JSON export.

## What it does on iPhone

- **Record.** Pick your heart-rate belt, wait for GPS, and tap **Start**. If the belt isn't working, you can run with GPS only. Losing GPS doesn't stop the clock.
- **Recover.** If the app is interrupted mid-run, you can resume, keep what was recorded, or discard it.
- **Save.** A finished run waits on the phone until the backup is confirmed. If you're offline, it tries again later.
- **Review.** **History** shows each run's route, kilometre splits, pace, and heart rate. Open a saved run to download its recording or remove it from your account.
- **Coach.** Ask for feedback on a saved run and get one observation and one suggestion for next time. Your location isn't sent.
- **Account.** Sign in with Apple. Deleting your account erases your runs from the cloud.

## Status

Better Run is in personal testing. A 33-minute indoor trial with the phone locked and offline kept its GPS and heart-rate data, and backing up and downloading a run works on a real phone. Outdoor route quality, belt reconnection, and battery use haven't been tested yet.

## How it works

```mermaid
flowchart LR
  gps["Phone GPS"] --> app["Better Run<br/>on iPhone or Android"]
  belt["Heart-rate belt"] --> app
  app <--> db[("Recordings<br/>on the phone")]
  app -- iPhone backup --> cloud["Private backend<br/>on Cloudflare"]
  cloud --> coach["Coaching"]
```

The phone does all the recording and works without a connection. The backend on Cloudflare stores account details and finished runs, and answers coaching requests.

## Learn more

- [Product spec](docs/SPEC.md): what the app must do and why.
- [Develop Better Run](docs/DEVELOPMENT.md): architecture, building, testing, and running a trial on a phone.
- [Recording data and limits](docs/RECORDING.md): what each reading stores and the recorder's bounds.
- [Backend README](backend/README.md): the Cloudflare Worker, local development, and deployment.
- [Rune app setup](rune-app/README.md) for desktop development and mobile builds.
