import assert from "node:assert/strict";
import { readdir, readFile } from "node:fs/promises";
import test from "node:test";

import { Log, LogLevel, Miniflare } from "miniflare";

const origin = "https://better-run.test";

async function setup(context, outboundService) {
  const bundle = await readFile(new URL(
    "../.cloudflare/output/v1/workers/default/bundle/index.js", import.meta.url,
  ), "utf8");

  const worker = new Miniflare({
    workers: [{ config: {
      name: "auth-runtime-test",
      compatibilityDate: "2026-11-25",
      manifest: {
        mainModule: "index.js",
        modules: { "index.js": { type: "esm", contents: bundle } },
      },
      env: {
        DB: { type: "d1", id: crypto.randomUUID() },
        RECORDINGS: { type: "r2", name: "auth-runtime-test" },
        AUTH_RATE_LIMIT: { type: "rate-limit", namespace: "773201", simple: { limit: 2, period: 60 } },
        APPLE_CLIENT_ID: { type: "json", value: "test.example.BetterRun" },
      },
    }, dev: { outboundService } }],
    enableDevRegistry: false,
    log: new Log(LogLevel.ERROR),
    telemetry: { enabled: false },
    port: 0,
  });

  context.after(() => worker.dispose());
  const db = await worker.getD1Database("DB");

  for (const migration of (await readdir(new URL("../migrations/", import.meta.url))).sort()) {
    const sql = await readFile(new URL(`../migrations/${migration}`, import.meta.url), "utf8");

    await db.batch(sql.split(";").flatMap((statement) => statement.trim() ? [db.prepare(statement)] : []));
  }

  return { worker, db };
}

async function submitAppleSession(worker) {
  const challenge = await worker.dispatchFetch(`${origin}/v1/auth/apple/challenge`, { method: "POST" });

  assert.equal(challenge.status, 200);
  const { challengeID } = await challenge.json();
  const header = Buffer.from(JSON.stringify({ alg: "RS256", kid: "synthetic-key" })).toString("base64url");

  return worker.dispatchFetch(`${origin}/v1/auth/apple/session`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ challengeID, identityToken: `${header}.e30.AA`, authorizationCode: "synthetic-code" }),
  });
}

test("the Worker limits Apple challenge and session requests before parsing credentials", async (context) => {
  const { worker, db } = await setup(context);
  const first = await worker.dispatchFetch(`${origin}/v1/auth/apple/challenge`, { method: "POST" });

  assert.equal(first.status, 200, await first.clone().text());
  assert.ok((await first.json()).challengeID);

  const malformed = await worker.dispatchFetch(`${origin}/v1/auth/apple/session`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: "{}",
  });

  assert.equal(malformed.status, 400);
  const limited = await worker.dispatchFetch(`${origin}/v1/auth/apple/challenge`, { method: "POST" });

  assert.equal(limited.status, 429, await limited.clone().text());
  assert.equal(limited.headers.get("Retry-After"), "60");
  assert.equal(await db.prepare("SELECT count(*) AS n FROM login_challenges").first("n"), 1);
});

test("the Worker fetches Apple's identity keys once before rejecting unknown signing keys", async (context) => {
  const requests = [];

  const { worker } = await setup(context, {
    type: "node-handler",
    handler(request, response) {
      requests.push(request.url);
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end('{"keys":[]}');
    },
  });

  const session = await submitAppleSession(worker);
  const header = Buffer.from(JSON.stringify({ alg: "RS256", kid: "synthetic-key" })).toString("base64url");

  const notification = await worker.dispatchFetch(`${origin}/v1/auth/apple/notifications`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ payload: `${header}.e30.AA` }),
  });

  assert.equal(session.status, 401, await session.clone().text());
  assert.equal(notification.status, 401, await notification.clone().text());
  assert.deepEqual(requests.map((url) => new URL(url, "https://appleid.apple.com").pathname), ["/auth/keys"]);
});

test("the Worker rejects a redirect from Apple's identity key endpoint", async (context) => {
  const requests = [];

  const { worker } = await setup(context, {
    type: "node-handler",
    handler(request, response) {
      requests.push(request.url);
      response.writeHead(302, { Location: "https://redirect.example/other-keys" });
      response.end();
    },
  });

  const session = await submitAppleSession(worker);

  assert.equal(session.status, 503, await session.clone().text());
  assert.deepEqual(requests.map((url) => new URL(url, "https://appleid.apple.com").pathname), ["/auth/keys"]);
});

test("account cleanup erases application content while Apple revocation retries", async (context) => {
  const { worker, db } = await setup(context);
  const account = crypto.randomUUID();
  const run = crypto.randomUUID();
  const secret = "e".repeat(64);
  const encryptedCredential = "test-credential-with-unavailable-key";

  await db.batch([
    db.prepare("INSERT INTO accounts (id, state) VALUES (?1, 'deleting')").bind(account),
    db.prepare(`
      INSERT INTO apple_identities (subject, account_id, refresh_credential, authorized_at)
      VALUES ('synthetic-apple-subject', ?1, ?2, unixepoch())
    `).bind(account, encryptedCredential),
    db.prepare(`
      INSERT INTO account_deletion_jobs (account_id, next_attempt_at, drain_until)
      VALUES (?1, unixepoch() - 1, unixepoch() - 1)
    `).bind(account),
    db.prepare(`
      INSERT INTO device_sessions (id, account_id, secret_sha256, expires_at, revoked_at)
      VALUES (?1, ?2, ?3, unixepoch() + 3600, unixepoch())
    `).bind(crypto.randomUUID(), account, secret),
    db.prepare("INSERT INTO guidance_budget (account_id, hour, requests) VALUES (?1, 0, 1)").bind(account),
    db.prepare(`
      INSERT INTO runs (
        account_id, run_id, declaration_sha256, recording_sha256, recording_bytes, recording_format,
        object_key, started_at_ms, summary_json, detail_json, saved_at
      ) VALUES (?1, ?2, ?3, ?3, 1, 1, ?4, 1, '{}', '{}', unixepoch())
    `).bind(account, run, secret, `recordings/${account}/${run}`),
    db.prepare(`
      INSERT INTO run_deletions (account_id, run_id, next_attempt_at) VALUES (?1, ?2, unixepoch())
    `).bind(account, crypto.randomUUID()),
  ]);

  const fetcher = await worker.getWorker();
  const scheduled = await fetcher.scheduled({ cron: "*/5 * * * *" });

  assert.equal(scheduled.outcome, "ok");

  const remaining = await db.prepare(`
    SELECT
      (SELECT count(*) FROM runs) AS runs,
      (SELECT count(*) FROM run_deletions) AS discarded_runs,
      (SELECT count(*) FROM guidance_budget) AS guidance,
      (SELECT count(*) FROM device_sessions) AS sessions,
      (SELECT state FROM accounts WHERE id = ?1) AS state,
      (SELECT refresh_credential FROM apple_identities WHERE account_id = ?1) AS credential,
      (SELECT apple_revoked_at FROM account_deletion_jobs WHERE account_id = ?1) AS revoked
  `).bind(account).first();

  assert.deepEqual(remaining, {
    runs: 0, discarded_runs: 0, guidance: 0, sessions: 0, state: "deleting", credential: encryptedCredential, revoked: null,
  });
});

// Each table with an `account_id` column must be erased by its feature's `eraseAccount` while
// Apple revocation retries, or be kept until the purge on purpose. A new migration fails here
// until its table is placed in one list.
const erasedWhileRevocationRetries = ["device_sessions", "guidance_budget", "run_deletions", "runs"];
const keptUntilPurge = ["account_deletion_jobs", "apple_identities", "recording_writes"];

test("every per-account table is either erased during cleanup or kept until the purge", async (context) => {
  const { db } = await setup(context);

  const { results } = await db.prepare(`
    SELECT m.name FROM sqlite_master m, pragma_table_info(m.name) c
    WHERE m.type = 'table' AND c.name = 'account_id'
    ORDER BY m.name
  `).all();

  assert.deepEqual(
    results.map((table) => table.name),
    [...erasedWhileRevocationRetries, ...keptUntilPurge].sort(),
  );
});
