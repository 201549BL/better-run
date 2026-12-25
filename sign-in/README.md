# Better Run Sign-in

A small Worker at `https://better-run.app` that lets the apps sign in with an AT Protocol account. It has no database and never sees tokens or runs.

Each device holds its own DPoP key and tokens, and sends runs straight to the runner's PDS. The Worker signs a 60-second assertion that proves a request comes from Better Run. That makes the apps a confidential client, whose sessions last up to two years instead of two weeks.

| Endpoint | Purpose |
|---|---|
| `GET /oauth-client-metadata.json` | The OAuth client ID, public key and scope |
| `POST /oauth/client-assertion` | Takes a DPoP proof and an issuer, and returns an assertion bound to that proof's key |
| `GET /oauth/callback` | Where the PDS returns the runner. The app intercepts it |
| `GET /.well-known/apple-app-site-association` | Lets iOS hand the callback to the app |

## Develop and deploy

```sh
npm ci
npm run check
npm test
npm run deploy
```

`CLIENT_PRIVATE_KEY` is a Worker secret: a P-256 private key as PKCS#8. Cloudflare can't show it again, and there is no other copy. Replacing the key or changing `CLIENT_ORIGIN` signs every runner out. Their runs are unaffected.

The lint rules in `tools/oxlint/` are vendored. [UPSTREAM.md](tools/oxlint/anti-slop/UPSTREAM.md) says where they come from.

## Check it with a real account

Run these from the repo root. Each opens the browser for approval. The first saves one run in the private ring, reads it back and deletes it. The second adds exported recordings and keeps them, skipping any that are already there. The third converts the runs that the first builds saved to one record with a `.fit` file. It writes each original recording to `FOLDER` before deleting it from the account.

```sh
swift run --package-path ios/Recorder run-space-probe https://better-run.app HANDLE recording.json
swift run --package-path ios/Recorder run-space-probe import https://better-run.app HANDLE recording.json...
swift run --package-path ios/Recorder run-space-probe convert https://better-run.app HANDLE FOLDER
```

## The old backend

An earlier Worker, `better-run-backend`, is still deployed. It had Apple sign-in, run storage and coaching, and its code was last in this repository at commit `b1246a1`. Before you remove it, export the recordings in its R2 bucket and add them with `run-space-probe import`.
