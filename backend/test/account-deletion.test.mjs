import assert from "node:assert/strict";
import test from "node:test";

import { Effect, Layer } from "effect";

import { AccountUnavailable } from "../src/accounts/Account.ts";
import { DeletionJobStore, processAccountDeletions } from "../src/accounts/AccountDeletion.ts";
import { Apple } from "../src/accounts/Apple.ts";
import { Coaching } from "../src/coaching/Coaching.ts";
import { Runs } from "../src/runs/Runs.ts";

// Unit tests for the deletion job. Every dependency is a fake that records what the job asked for.

const now = () => Math.floor(Date.now() / 1000);

function deletionPass({ jobs, revoke = () => Effect.void, recordingsLeft = 0, outstandingWrites = false, failFor = [] }) {
  const calls = [];
  const queue = [...jobs];
  let remaining = recordingsLeft;

  const record = (name, ...args) => Effect.sync(() => calls.push([name, ...args]));

  const store = {
    cleanExpired: () => record("cleanExpired"),
    claim: () => Effect.sync(() => queue.shift() ?? null),
    retry: (accountID, delay) => record("retry", accountID, delay),
    credential: (accountID) => Effect.succeed({ subject: `apple-${accountID}`, encryptedToken: "sealed" }),
    markRevoked: (accountID) => record("markRevoked", accountID),
    eraseSessions: (accountID) => record("eraseSessions", accountID),
    purgeAccount: (accountID) => record("purgeAccount", accountID),
    finish: (accountID) => record("finish", accountID),
  };

  const ports = Layer.mergeAll(
    Layer.succeed(DeletionJobStore, store),
    Layer.succeed(Apple, { revokeCredential: revoke }),
    Layer.succeed(Runs, {
      sweepAccountRecordings: (accountID) => Effect.sync(() => {
        calls.push(["sweep", accountID]);

        return remaining-- > 0;
      }),
      hasOpenWrites: (accountID) => failFor.includes(accountID)
        ? Effect.fail(new AccountUnavailable())
        : Effect.succeed(outstandingWrites),
      eraseAccount: (accountID) => record("eraseRuns", accountID),
      cleanExpiredWrites: () => record("cleanExpiredWrites"),
    }),
    Layer.succeed(Coaching, { eraseAccount: (accountID) => record("eraseGuidance", accountID) }),
  );

  return Effect.runPromise(processAccountDeletions.pipe(Effect.provide(ports))).then(() => calls);
}

const job = (accountID, overrides = {}) => ({
  accountID,
  drainUntil: now() - 1,
  appleRevokedAt: null,
  sweepUntil: null,
  ...overrides,
});

test("deletion waits for the drain window before touching recordings", async () => {
  const calls = await deletionPass({ jobs: [job("a", { drainUntil: now() + 600 })] });

  assert.deepEqual(calls, [["cleanExpired"], ["cleanExpiredWrites"], ["markRevoked", "a"], ["retry", "a", 60]]);
});

test("deletion purges the account once Apple is revoked and no recordings remain", async () => {
  const calls = await deletionPass({ jobs: [job("a")] });

  assert.deepEqual(calls, [["cleanExpired"], ["cleanExpiredWrites"], ["markRevoked", "a"], ["sweep", "a"], ["purgeAccount", "a"]]);
});

test("deletion erases content but keeps the account while Apple revocation keeps failing", async () => {
  const warn = console.warn;
  console.warn = () => {};

  try {
    const calls = await deletionPass({ jobs: [job("a")], revoke: () => Effect.fail(new AccountUnavailable()) });

    assert.deepEqual(calls, [["cleanExpired"], ["cleanExpiredWrites"], ["sweep", "a"], ["eraseRuns", "a"], ["eraseGuidance", "a"], ["eraseSessions", "a"], ["retry", "a", 60]]);
  } finally {
    console.warn = warn;
  }
});

test("a failing job is leased again without blocking the next one", async () => {
  const warn = console.warn;
  console.warn = () => {};

  try {
    const calls = await deletionPass({
      jobs: [job("broken", { appleRevokedAt: 1 }), job("b", { appleRevokedAt: 1 })],
      failFor: ["broken"],
    });

    assert.deepEqual(calls, [["cleanExpired"], ["cleanExpiredWrites"], ["retry", "broken", 300], ["sweep", "b"], ["purgeAccount", "b"]]);
  } finally {
    console.warn = warn;
  }
});

test("after the purge, deletion keeps sweeping until the window closes", async () => {
  const open = await deletionPass({ jobs: [job("a", { appleRevokedAt: 1, sweepUntil: now() + 600 })] });
  const closed = await deletionPass({ jobs: [job("a", { appleRevokedAt: 1, sweepUntil: now() - 1 })] });

  assert.deepEqual(open, [["cleanExpired"], ["cleanExpiredWrites"], ["sweep", "a"], ["retry", "a", 900]]);
  assert.deepEqual(closed, [["cleanExpired"], ["cleanExpiredWrites"], ["sweep", "a"], ["finish", "a"]]);
});
