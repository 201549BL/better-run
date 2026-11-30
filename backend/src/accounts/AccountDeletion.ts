import { Clock, Context, Effect, Layer } from "effect";

import { Coaching } from "../coaching/Coaching.ts";
import { Runs } from "../runs/Runs.ts";
import { loggedAs } from "../shared/Failure.ts";
import { AccountUnavailable } from "./Account.ts";
import { Apple } from "./Apple.ts";

export interface DeletionJob {
  readonly accountID: string;
  readonly drainUntil: number;
  readonly appleRevokedAt: number | null;
  readonly sweepUntil: number | null;
}

interface RevocationCredential {
  readonly subject: string;
  readonly encryptedToken: string | null;
}

export class DeletionJobStore extends Context.Service<DeletionJobStore, {
  /** Removes a bounded batch of expired challenges and sessions. */
  readonly cleanExpired: () => Effect.Effect<void, AccountUnavailable>;
  /** Leases the next due job for `leaseSeconds`, or returns `null` when none is due. */
  readonly claim: (leaseSeconds: number) => Effect.Effect<DeletionJob | null, AccountUnavailable>;
  readonly retry: (accountID: string, delaySeconds: number) => Effect.Effect<void, AccountUnavailable>;
  readonly credential: (accountID: string) => Effect.Effect<RevocationCredential | null, AccountUnavailable>;
  readonly markRevoked: (accountID: string) => Effect.Effect<void, AccountUnavailable>;
  readonly eraseSessions: (accountID: string) => Effect.Effect<void, AccountUnavailable>;
  /** Deletes the account row, then schedules re-sweeps of R2 for `resweepWindow` seconds. */
  readonly purgeAccount: (accountID: string, resweepWindow: number, delaySeconds: number) => Effect.Effect<void, AccountUnavailable>;
  readonly finish: (accountID: string) => Effect.Effect<void, AccountUnavailable>;
}>()("better-run/DeletionJobStore") {}

/**
 * Scheduled account deletion. Each pass claims a few jobs and moves each one forward:
 * revoke Apple, wait for in-flight uploads to drain, sweep recordings, erase rows,
 * then keep re-sweeping R2 for a day before finishing.
 */

const workerLeaseSeconds = 5 * 60;
const resweepSeconds = 15 * 60;
const resweepWindowSeconds = 24 * 60 * 60;
const retrySeconds = 60;
const jobsPerPass = 8;

// Adapters log the underlying cause; these lines say which job it stalled.
const warn = (event: string, accountID?: string) => Effect.sync(() => console.warn({ event, accountID }));

/** Resolves `true` once Apple access is revoked. A failure is logged and retried on a later pass. */
const revokeApple = (accountID: string) => Effect.gen(function* () {
  const jobs = yield* DeletionJobStore;
  const apple = yield* Apple;

  const credential = yield* jobs.credential(accountID);

  if (credential?.encryptedToken) yield* apple.revokeCredential(credential.subject, credential.encryptedToken);

  yield* jobs.markRevoked(accountID);

  return true;
}).pipe(Effect.catch(() => warn("apple_account_revocation_retry", accountID).pipe(Effect.as(false))));

/**
 * Erases what every feature stores for the account while the account row stays as the Apple
 * identity fence. Each feature owns its tables, so a feature that stores per-account data adds
 * its `eraseAccount` here. The purge's `ON DELETE CASCADE` covers the rest once Apple is revoked.
 */
const eraseContent = (accountID: string) => Effect.gen(function* () {
  const jobs = yield* DeletionJobStore;
  const runs = yield* Runs;
  const coaching = yield* Coaching;

  yield* runs.eraseAccount(accountID);
  yield* coaching.eraseAccount(accountID);
  yield* jobs.eraseSessions(accountID);
});

const processDeletion = Effect.fn("processDeletion")(function* (job: DeletionJob) {
  const jobs = yield* DeletionJobStore;
  const runs = yield* Runs;
  const { accountID } = job;
  const now = Math.floor((yield* Clock.currentTimeMillis) / 1000);

  if (job.sweepUntil !== null) {
    const removedObjects = yield* runs.sweepAccountRecordings(accountID);

    if (!removedObjects && job.sweepUntil <= now) return yield* jobs.finish(accountID);

    return yield* jobs.retry(accountID, removedObjects ? retrySeconds : resweepSeconds);
  }

  const appleRevoked = job.appleRevokedAt !== null || (yield* revokeApple(accountID));
  const outstanding = yield* runs.hasOpenWrites(accountID);

  if (job.drainUntil > now || outstanding) return yield* jobs.retry(accountID, retrySeconds);

  const removedObjects = yield* runs.sweepAccountRecordings(accountID);

  if (removedObjects) return yield* jobs.retry(accountID, retrySeconds);

  if (!appleRevoked) {
    yield* eraseContent(accountID);

    return yield* jobs.retry(accountID, retrySeconds);
  }

  return yield* jobs.purgeAccount(accountID, resweepWindowSeconds, resweepSeconds);
});

/** One scheduled pass. A failing job is logged and leased again; it never blocks the others. */
export const processAccountDeletions = Effect.gen(function* () {
  const jobs = yield* DeletionJobStore;
  const runs = yield* Runs;

  yield* jobs.cleanExpired().pipe(
    Effect.andThen(runs.cleanExpiredWrites()),
    Effect.catch(() => warn("expired_row_cleanup_retry")),
  );

  for (let index = 0; index < jobsPerPass; index += 1) {
    const job = yield* jobs.claim(workerLeaseSeconds);

    if (!job) return;

    yield* processDeletion(job).pipe(Effect.catch(() =>
      warn("account_deletion_retry", job.accountID).pipe(Effect.andThen(jobs.retry(job.accountID, workerLeaseSeconds))),
    ));
  }
});

const query = <A>(execute: () => Promise<A>) =>
  Effect.tryPromise({ try: execute, catch: loggedAs("account_deletion_d1", () => new AccountUnavailable()) });

export const DeletionJobStoreD1 = (database: () => D1Database) => Layer.succeed(DeletionJobStore, {
  cleanExpired: () => query(async () => {
    const db = database();

    await db.batch([
      db.prepare(`
        DELETE FROM login_challenges WHERE id IN (
          SELECT id FROM login_challenges WHERE expires_at <= unixepoch() LIMIT 200
        )
      `),
      db.prepare(`
        DELETE FROM device_sessions WHERE id IN (
          SELECT id FROM device_sessions WHERE expires_at <= unixepoch() LIMIT 200
        )
      `),
    ]);
  }),

  claim: (leaseSeconds) => query(() => database().prepare(`
    UPDATE account_deletion_jobs SET next_attempt_at = unixepoch() + ?1
    WHERE account_id = (
      SELECT account_id FROM account_deletion_jobs
      WHERE next_attempt_at <= unixepoch()
      ORDER BY next_attempt_at LIMIT 1
    )
    RETURNING account_id AS accountID, drain_until AS drainUntil,
      apple_revoked_at AS appleRevokedAt, sweep_until AS sweepUntil
  `).bind(leaseSeconds).first<DeletionJob>()),

  retry: (accountID, delaySeconds) => query(async () => {
    await database().prepare(`
      UPDATE account_deletion_jobs SET next_attempt_at = unixepoch() + ?1 WHERE account_id = ?2
    `).bind(delaySeconds, accountID).run();
  }),

  credential: (accountID) => query(() => database().prepare(`
    SELECT subject, refresh_credential AS encryptedToken FROM apple_identities WHERE account_id = ?1
  `).bind(accountID).first<RevocationCredential>()),

  markRevoked: (accountID) => query(async () => {
    const db = database();

    await db.batch([
      db.prepare("UPDATE apple_identities SET refresh_credential = NULL WHERE account_id = ?1").bind(accountID),
      db.prepare(`
        UPDATE account_deletion_jobs SET apple_revoked_at = unixepoch() WHERE account_id = ?1
      `).bind(accountID),
    ]);
  }),

  eraseSessions: (accountID) => query(async () => {
    await database().prepare("DELETE FROM device_sessions WHERE account_id = ?1").bind(accountID).run();
  }),

  purgeAccount: (accountID, resweepWindow, delaySeconds) => query(async () => {
    const db = database();

    await db.batch([
      db.prepare(`
        DELETE FROM accounts
        WHERE id = ?1 AND state = 'deleting'
          AND EXISTS (
            SELECT 1 FROM account_deletion_jobs WHERE account_id = ?1 AND apple_revoked_at IS NOT NULL
          )
      `).bind(accountID),
      db.prepare(`
        UPDATE account_deletion_jobs
        SET sweep_until = unixepoch() + ?2, next_attempt_at = unixepoch() + ?3
        WHERE account_id = ?1 AND NOT EXISTS (SELECT 1 FROM accounts WHERE id = ?1)
      `).bind(accountID, resweepWindow, delaySeconds),
    ]);
  }),

  finish: (accountID) => query(async () => {
    await database().prepare("DELETE FROM account_deletion_jobs WHERE account_id = ?1").bind(accountID).run();
  }),
});
