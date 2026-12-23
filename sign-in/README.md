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

This Worker is separate from `better-run-backend`, which has its own `ATPROTO_` secrets for a different client.

## Check it with a real account

Run these from the repo root. Both open the browser for approval. The first saves one run in the private ring, reads it back and deletes it. The second adds exported recordings and keeps them, skipping any that are already there.

```sh
swift run --package-path ios/Recorder run-space-probe https://better-run.app HANDLE recording.json
swift run --package-path ios/Recorder run-space-probe import https://better-run.app HANDLE recording.json...
```
