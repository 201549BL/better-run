# Better Run Backend

The Effect Worker serves Apple sign-in, cloud runs, and coaching. D1 owns accounts, sessions, and run visibility. Private R2 stores finalized recording files.

## Source layout

Each feature is one folder with one file per seam:

| File | Contents |
|---|---|
| `X.ts` | Schemas, IDs, errors, and pure rules. Other features import these freely. |
| `Xs.ts` | The feature's main service: its `Context.Service` tag next to the layer that implements it, such as `Runs` and `RunsD1`. It owns its SQL. |
| A smaller service file | A dependency worth swapping, such as an external system (R2, Apple, the AI model) or one a unit test fakes. Private to its feature. |
| `XApi.ts` | The feature's HTTP contract, added to `Api.ts`. |
| `XHttp.ts` | Handlers. They decode requests and call the service. |

A dependency gets its own service only when something needs to swap it. Tests swap any service with `Layer.succeed(Tag, fake)`, as in [coaching.test.mjs](test/coaching.test.mjs). Schemas and SQL stay plain modules.

`app/Layers.ts` builds every service from the Worker env. `app/HttpApp.ts` and `app/Jobs.ts` take the ones they need. `npm run lint` enforces four rules (see `overrides` in `.oxlintrc.json`). Only `main.ts` imports `app/`. Only `app/` imports handlers. Another feature's private services are off limits. Only contracts, handlers and `shared/Session.ts` import HTTP.

```text
src/
├── main.ts                Cloudflare entry points. Delegates to app/
├── Api.ts                 The whole public HTTP contract, composed from each XApi.ts
├── app/                   Composition root
│   ├── Layers.ts          Builds every service on its Cloudflare binding
│   ├── HttpApp.ts         Plugs services into handlers and serves HTTP
│   └── Jobs.ts            Runs the scheduled account deletion job
├── shared/                Imports no feature
│   ├── Session.ts         Session type, SessionExpired, and the RequireSession middleware declaration
│   ├── ActiveSessionSql.ts  The "session is still valid" SQL predicate
│   ├── Failure.ts         Logs the cause of an infrastructure failure before it becomes a generic error
│   └── Encoding.ts        Text, hex, SHA-256, base64url
├── accounts/              Sign in with Apple, sessions, account deletion
│   ├── Account.ts         Schemas, errors, Apple identity types
│   ├── Accounts.ts        Service: sign-in, sessions, deletion requests. Owns the accounts SQL
│   ├── Apple.ts           Service: Apple identity, plus refresh-token sealing
│   ├── AppleClient.ts     Apple JWT verification and REST calls
│   ├── AccountDeletion.ts The cron job and its D1 job store
│   ├── AccountsApi.ts     Contract
│   └── AccountsHttp.ts    Handlers, RequireSession, and the Apple rate limit
├── runs/                  Save, retries, history, recording export and discard
│   ├── Run.ts             Schemas, errors, history cursor, declaration fingerprint
│   ├── Runs.ts            Service: save, retry, history, export. Owns the runs SQL
│   ├── Recordings.ts      Service: recording bytes in R2
│   ├── RunsApi.ts         Contract
│   └── RunsHttp.ts        Handlers
└── coaching/              Guidance for a saved run
    ├── Guidance.ts        Schemas and errors
    ├── Coaching.ts        Service: one coaching answer for a saved run
    ├── CoachModel.ts      Service: the model, through AI Gateway
    ├── GuidanceBudget.ts  Service: the hourly request budget in D1
    ├── CoachingApi.ts     Contract
    └── CoachingHttp.ts    Handlers
```

To add a feature, copy the shape of `coaching/`, add its group to `Api.ts`, build its layer in `app/Layers.ts`, and wire its handlers in `app/HttpApp.ts`. Give its tables their own migration, and touch them only from that feature.

A feature that stores per-account data needs an `eraseAccount` on its main service, called from `eraseContent` in [AccountDeletion.ts](src/accounts/AccountDeletion.ts). That erase runs while Apple revocation is still retrying and the account row has to stay. Once Apple is revoked, the purge deletes the account and `ON DELETE CASCADE` removes the rest. A test in [accounts-runtime.test.mjs](test/accounts-runtime.test.mjs) fails until every table with an `account_id` column is listed as erased during cleanup or kept until the purge. When code turns an unexpected failure into a generic error, pass the cause through `loggedAs` from `shared/Failure.ts`. Responses never carry the cause, so that log is the only trace of it.

The two save endpoints are declared in [RunsApi.ts](src/runs/RunsApi.ts). [RunsHttp.ts](src/runs/RunsHttp.ts) decodes the declaration or extracts the byte stream, then calls [Runs.ts](src/runs/Runs.ts). That service decides when a run becomes visible and what to return on a retry, and owns the D1 metadata and write leases. [Recordings.ts](src/runs/Recordings.ts) owns R2 streaming, checksum verification, and sweeping a deleted account's recordings.

`DELETE /v1/runs/:runId` removes a saved run from the owner's History and records its deletion in one D1 transaction. The deletion record prevents an upload retry from recreating the run. The scheduled job removes its R2 recording after open writes have drained.

## Local development

Use Node 22.23+, 24.22+, or 26.12+ within those release lines.

```sh
npm ci
npm run check
npm test
```

Tests run the compiled Worker with isolated local D1 and R2 bindings. To use the dev server, apply the schema first and pick an unused port for this worktree.

```sh
npx cf d1 migrations apply 09afa890-a620-434d-90af-c56e52e43a91 --local
npm run dev -- --port 4321
curl --fail http://127.0.0.1:4321/health
```

A Debug simulator build accepts `BETTER_RUN_BACKEND_URL=http://127.0.0.1:4321` in its launch environment. Signed builds use the HTTPS origin in the Xcode build setting `BETTER_RUN_BACKEND_URL`.

## Configure a deployment

Use a dedicated D1 database and private R2 bucket for each environment. Set the resource names in `cloudflare.config.ts` and apply `migrations/` to that environment’s D1 database ID before serving traffic.

Set these Worker secrets through Cloudflare:

| Name | Value |
|---|---|
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `APPLE_KEY_ID` | Sign in with Apple key ID |
| `APPLE_PRIVATE_KEY` | PKCS#8 PEM or its base64 body |
| `APPLE_TOKEN_ENCRYPTION_KEY` | 32 random bytes encoded as unpadded base64url |
| `AI_GATEWAY_ID` | The environment’s AI Gateway ID |

Enable Sign in with Apple for the App ID matching `APPLE_CLIENT_ID`. Register the Worker’s HTTPS `/v1/auth/apple/notifications` URL for Apple’s server notifications. Upload the signing and encryption secrets before validating a real session. Keep the R2 bucket private and configure the AI Gateway with Unified Billing. Coaching sends metrics without coordinates or account IDs and requests disabled caching and logging.

Use an account-unique rate limit namespace for each environment. Before reopening traffic after a D1 restore, invalidate restored sessions, reconcile restored runs with R2, and replay account deletions recorded after the restore point.

## Signed iPhone verification

A development-signed build ran on a physical iPhone with the deployed HTTPS endpoint supplied through `BETTER_RUN_BACKEND_URL`. Sign in with Apple completed the credential exchange and issued an active Better Run session.

A 10.5-second GPS-only recording uploaded successfully and produced one saved run. Opening it in History downloaded the 22,111-byte JSON file. Its independently calculated SHA-256 matched the checksum Cloudflare stored for the upload.

## Move existing recordings

The iPhone Account tab can assign an existing local recording to the signed-in account after confirmation. For verified JSON exports, the host importer uses the same API and preserves the original file bytes. Inspect the file first and compare the checksum with the legacy manifest.

```sh
swift run --package-path ios/Recorder run-import inspect recording.json
swift run --package-path ios/Recorder run-import upload recording.json SHA256 https://BACKEND session.json
```

Run these commands from the repo root. The owner-only session file contains the new account’s `accountID`, `token`, and Unix `expiresAt`. The importer verifies the signed-in account and the expected checksum. If several legacy exports have the same run ID, select the intended finalized version before importing and retain the original archive. A conflicting import leaves the saved run intact.
