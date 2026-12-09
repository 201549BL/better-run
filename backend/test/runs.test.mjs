import assert from "node:assert/strict";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import test from "node:test";
import { setTimeout as sleep } from "node:timers/promises";

import { Log, LogLevel, Miniflare } from "miniflare";

const origins = "https://better-run.test";
const fixture = new TextEncoder().encode('{"test":"recording"}');
const hash = (value) => createHash("sha256").update(value).digest("hex");

function declaration(content = fixture) {
  return {
    recordingFormat: 2,
    recordingBytes: content.byteLength,
    recordingSha256: hash(content),
    detail: {
      startedAtMs: 1000,
      endedAtMs: 2000,
      activeSeconds: 1,
      distanceMetres: null,
      secondsPerKilometre: null,
      calculationVersion: 1,
      route: [{ latitude: 59.91, longitude: 10.75 }],
      splits: [],
      averageBPM: 130,
      maximumBPM: 132,
    },
  };
}

async function setup(context) {
  const bundle = await readFile(new URL(
    "../.cloudflare/output/v1/workers/default/bundle/index.js", import.meta.url,
  ), "utf8");

  const worker = new Miniflare({
    workers: [{
      config: {
        name: "better-run-test",
        compatibilityDate: "2026-11-25",
        manifest: {
          mainModule: "index.js",
          modules: { "index.js": { type: "esm", contents: bundle } },
        },
        env: {
          DB: { type: "d1", id: randomUUID() },
          RECORDINGS: { type: "r2", name: "better-run-test" },
        },
      },
    }],
    enableDevRegistry: false,
    log: new Log(LogLevel.ERROR),
    telemetry: { enabled: false },
    port: 0,
  });

  context.after(() => worker.dispose());
  const db = await worker.getD1Database("DB");
  const r2 = await worker.getR2Bucket("RECORDINGS");

  for (const migration of (await readdir(new URL("../migrations/", import.meta.url))).sort()) {
    const sql = await readFile(new URL(`../migrations/${migration}`, import.meta.url), "utf8");

    const statements = sql.split(";").flatMap((statement) =>
      statement.trim() ? [db.prepare(statement)] : []);

    await db.batch(statements);
  }

  return { worker, db, r2 };
}

async function account(db) {
  const id = randomUUID();
  const session = randomUUID();
  const secret = randomBytes(32).toString("base64url");

  await db.batch([
    db.prepare("INSERT INTO accounts(id) VALUES(?)").bind(id),
    db.prepare(`INSERT INTO device_sessions(id, account_id, secret_sha256, expires_at)
      VALUES (?, ?, ?, unixepoch() + 3600)`).bind(session, id, hash(secret)),
  ]);

  return { id, session, token: `${session}.${secret}` };
}

function fetchAs(worker, identity, path, options = {}) {
  return worker.dispatchFetch(`${origins}${path}`, {
    ...options,
    headers: { authorization: `Bearer ${identity.token}`, ...options.headers },
  });
}

function prepare(worker, identity, path, value = declaration()) {
  return fetchAs(worker, identity, path, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(value),
  });
}

function upload(worker, identity, path, content = fixture) {
  return fetchAs(worker, identity, `${path}/recording`, {
    method: "PUT",
    headers: { "Content-Type": "application/octet-stream", "If-None-Match": "*" },
    body: content,
  });
}

async function json(response, status) {
  assert.equal(response.status, status, await response.clone().text());
  assert.equal(response.headers.get("Cache-Control"), "private, no-store");

  return response.json();
}

test("pending, saved, replay, account isolation and exact export use the real Worker", async (context) => {
  const { worker, db } = await setup(context);
  const owner = await account(db);
  const stranger = await account(db);
  const id = randomUUID();
  const path = `/v1/runs/${id}`;

  assert.equal((await worker.dispatchFetch(`${origins}${path}`)).status, 401);
  assert.deepEqual(await json(await prepare(worker, owner, path), 202), { status: "upload_required" });
  assert.deepEqual(await json(await fetchAs(worker, owner, "/v1/runs"), 200), { items: [], nextCursor: null });
  assert.equal((await fetchAs(worker, owner, path)).status, 404);

  const receipt = await json(await upload(worker, owner, path), 201);
  assert.equal(receipt.status, "saved");
  assert.equal(receipt.runId, id);
  assert.equal(receipt.recordingSha256, hash(fixture));
  assert.deepEqual(await json(await prepare(worker, owner, path), 200), receipt);
  const explicitDefaultSegment = declaration();
  explicitDefaultSegment.detail.route[0].segment = 0;
  assert.deepEqual(await json(await prepare(worker, owner, path, explicitDefaultSegment), 200), receipt);
  assert.equal((await upload(worker, owner, path)).status, 412);

  const different = declaration();
  different.detail.activeSeconds = 2;
  assert.equal((await prepare(worker, owner, path, different)).status, 409);

  const history = await json(await fetchAs(worker, owner, "/v1/runs"), 200);
  assert.equal(history.items.length, 1);
  assert.equal(history.items[0].runId, id);
  assert.equal(history.items[0].activeSeconds, 1);
  assert.deepEqual(await json(await fetchAs(worker, owner, path), 200), { runId: id, detail: declaration().detail });
  assert.equal((await fetchAs(worker, stranger, path)).status, 404);
  assert.equal((await fetchAs(worker, stranger, `${path}/recording`)).status, 404);

  const exported = await fetchAs(worker, owner, `${path}/recording`);
  assert.equal(exported.status, 200);
  assert.equal(exported.headers.get("x-recording-sha256"), hash(fixture));
  assert.deepEqual(new Uint8Array(await exported.arrayBuffer()), fixture);
});

test("a completed R2 object stays hidden until replay publishes it", async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const id = randomUUID();
  const path = `/v1/runs/${id}`;

  await json(await prepare(worker, owner, path), 202);
  await r2.put(`recordings/${owner.id}/${id}`, fixture, { sha256: hash(fixture) });
  assert.equal((await fetchAs(worker, owner, path)).status, 404);
  assert.equal((await upload(worker, owner, path)).status, 412);

  const receipt = await json(await prepare(worker, owner, path), 200);
  assert.equal(receipt.recordingSha256, hash(fixture));
  assert.equal((await fetchAs(worker, owner, path)).status, 200);

  await r2.delete(`recordings/${owner.id}/${id}`);
  assert.equal((await prepare(worker, owner, path)).status, 503);
});

test("invalid bytes cannot publish, and a deleting account cannot recover an uploaded file", async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const id = randomUUID();
  const path = `/v1/runs/${id}`;
  const endsBeforeStart = declaration();
  endsBeforeStart.detail.endedAtMs = endsBeforeStart.detail.startedAtMs - 1;

  assert.equal((await prepare(worker, owner, path, endsBeforeStart)).status, 400);
  await json(await prepare(worker, owner, path), 202);
  const corrupt = fixture.slice();
  corrupt[0] = 1;

  assert.equal((await upload(worker, owner, path, corrupt)).status, 422);
  assert.equal((await upload(worker, owner, path, fixture.subarray(1))).status, 422);
  assert.equal((await fetchAs(worker, owner, path)).status, 404);

  await r2.put(`recordings/${owner.id}/${id}`, fixture, { sha256: hash(fixture) });
  await db.prepare("UPDATE accounts SET state = 'deleting' WHERE id = ?").bind(owner.id).run();
  assert.equal((await prepare(worker, owner, path)).status, 401);
  const savedAt = await db.prepare("SELECT saved_at FROM runs WHERE run_id = ?").bind(id).first("saved_at");
  assert.equal(savedAt, null);
});

test("concurrent files share one object and a stable receipt", async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const path = `/v1/runs/${randomUUID()}`;

  await json(await prepare(worker, owner, path), 202);

  const attempts = await Promise.all([
    upload(worker, owner, path),
    upload(worker, owner, path),
  ]);

  assert.deepEqual(attempts.map((response) => response.status).sort(), [201, 412]);
  const receiptResponse = attempts.find((response) => response.status === 201);
  assert.ok(receiptResponse);

  const receipt = await receiptResponse.json();
  assert.deepEqual(await json(await prepare(worker, owner, path), 200), receipt);
  assert.equal((await r2.list({ prefix: `recordings/${owner.id}/` })).objects.length, 1);
});

test("an owner can discard a saved run without allowing replay or changing another account", async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const stranger = await account(db);
  const id = randomUUID();
  const path = `/v1/runs/${id}`;
  const discard = (identity) => fetchAs(worker, identity, path, { method: "DELETE" });

  assert.equal((await worker.dispatchFetch(`${origins}${path}`, { method: "DELETE" })).status, 401);
  assert.equal((await discard(owner)).status, 404);

  await json(await prepare(worker, owner, path), 202);
  assert.equal((await discard(owner)).status, 404);
  await json(await upload(worker, owner, path), 201);
  assert.equal((await discard(stranger)).status, 404);

  await json(await prepare(worker, stranger, path), 202);
  await json(await upload(worker, stranger, path), 201);

  const attempts = await Promise.all([discard(owner), discard(owner)]);

  for (const response of attempts) {
    assert.equal(response.status, 202, await response.clone().text());
    assert.equal(await response.text(), "");
  }

  assert.deepEqual(await json(await fetchAs(worker, owner, "/v1/runs"), 200), { items: [], nextCursor: null });
  assert.equal((await fetchAs(worker, owner, path)).status, 404);
  assert.equal((await fetchAs(worker, owner, `${path}/recording`)).status, 404);
  assert.equal((await fetchAs(worker, owner, `${path}/guidance`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: "{}",
  })).status, 404);
  assert.equal((await prepare(worker, owner, path)).status, 410);
  assert.equal((await upload(worker, owner, path)).status, 410);
  assert.equal((await fetchAs(worker, stranger, path)).status, 200);
  assert.ok(await r2.head(`recordings/${stranger.id}/${id}`));

  const rows = await db.prepare("SELECT account_id FROM runs WHERE run_id = ?").bind(id).all();

  assert.deepEqual(rows.results, [{ account_id: stranger.id }]);
});

test("scheduled run deletion drains existing writes and removes late bytes on its resweep", async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const id = randomUUID();
  const path = `/v1/runs/${id}`;
  const key = `recordings/${owner.id}/${id}`;
  const lease = randomUUID();
  const fetcher = await worker.getWorker();

  async function schedule() {
    assert.equal((await fetcher.scheduled({ cron: "*/5 * * * *" })).outcome, "ok");
  }

  async function makeDeletionDue() {
    await db.prepare("UPDATE run_deletions SET next_attempt_at = unixepoch() - 1 WHERE account_id = ? AND run_id = ?")
      .bind(owner.id, id).run();
  }

  await json(await prepare(worker, owner, path), 202);
  await json(await upload(worker, owner, path), 201);
  assert.equal((await fetchAs(worker, owner, path, { method: "DELETE" })).status, 202);

  const drain = await db.prepare("SELECT next_attempt_at - unixepoch() AS seconds FROM run_deletions WHERE run_id = ?")
    .bind(id).first("seconds");

  assert.ok(drain > 240 && drain <= 300);
  await schedule();
  assert.ok(await r2.head(key));

  await db.prepare("INSERT INTO recording_writes (id, account_id, expires_at) VALUES (?, ?, unixepoch() + 300)")
    .bind(lease, owner.id).run();
  await makeDeletionDue();
  await schedule();
  assert.ok(await r2.head(key));

  await db.prepare("DELETE FROM recording_writes WHERE id = ?").bind(lease).run();
  await schedule();
  assert.equal(await r2.head(key), null);

  await r2.put(key, fixture, { sha256: hash(fixture) });
  await makeDeletionDue();
  await schedule();
  assert.equal(await r2.head(key), null);

  // Retrying after the object is already absent is also safe.
  await makeDeletionDue();
  await schedule();
  assert.equal(await db.prepare("SELECT next_attempt_at FROM run_deletions WHERE run_id = ?")
    .bind(id).first("next_attempt_at"), null);
  assert.equal((await fetchAs(worker, owner, path, { method: "DELETE" })).status, 202);
  assert.equal((await prepare(worker, owner, path)).status, 410);
});

test("guidance accepts only an owned, saved run and surfaces unavailable inference", async (context) => {
  const { worker, db } = await setup(context);
  const owner = await account(db);
  const stranger = await account(db);
  const path = `/v1/runs/${randomUUID()}`;

  const coach = (identity) => fetchAs(worker, identity, `${path}/guidance`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ goal: "easy" }),
  });

  assert.equal((await coach(owner)).status, 404);
  await json(await prepare(worker, owner, path), 202);
  assert.equal((await coach(owner)).status, 404);
  assert.equal((await coach(stranger)).status, 404);
  await json(await upload(worker, owner, path), 201);
  assert.equal((await coach(stranger)).status, 404);
  assert.equal((await coach(owner)).status, 503);

  const budgets = await db.prepare("SELECT account_id, requests FROM guidance_budget").all();
  assert.deepEqual(budgets.results, [{ account_id: owner.id, requests: 1 }]);
});

test("account deletion fences a recording streaming under an active lease", { timeout: 10_000 }, async (context) => {
  const { worker, db, r2 } = await setup(context);
  const owner = await account(db);
  const runId = randomUUID();
  const path = `/v1/runs/${runId}`;

  await json(await prepare(worker, owner, path), 202);
  const finish = Promise.withResolvers();

  const body = new ReadableStream({
    async start(controller) {
      controller.enqueue(fixture.subarray(0, 1));
      await finish.promise;
      controller.enqueue(fixture.subarray(1));
      controller.close();
    },
  });

  const transfer = fetchAs(worker, owner, `${path}/recording`, {
    method: "PUT",
    headers: { "Content-Type": "application/octet-stream", "If-None-Match": "*" },
    body,
    duplex: "half",
  });

  try {
    const leaseQuery = db.prepare(`
      SELECT expires_at - unixepoch() AS remaining FROM recording_writes WHERE account_id = ?
    `).bind(owner.id);

    let lease = null;

    for (let attempt = 0; attempt < 100 && lease === null; attempt++) {
      lease = await leaseQuery.first("remaining");

      if (lease === null) await sleep(20);
    }

    assert.ok(lease > 240 && lease <= 300);
    const deleted = await fetchAs(worker, owner, "/v1/account", { method: "DELETE" });
    assert.equal(deleted.status, 202);
  } finally {
    finish.resolve();
  }

  assert.equal((await transfer).status, 401);
  assert.equal((await r2.list({ prefix: `recordings/${owner.id}/` })).objects.length, 1);
  const savedAt = await db.prepare("SELECT saved_at FROM runs WHERE run_id = ?").bind(runId).first("saved_at");
  assert.equal(savedAt, null);
});
