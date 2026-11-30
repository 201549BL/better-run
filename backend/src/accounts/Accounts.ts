import { Context, Effect, Layer, Match } from "effect";

import { activeSessionSql } from "../shared/ActiveSessionSql.ts";
import { encodeText, randomSecret, sha256 } from "../shared/Encoding.ts";
import { loggedAs } from "../shared/Failure.ts";
import type { Session } from "../shared/Session.ts";
import { AccountUnauthorized, AccountUnavailable, deletionDrainSeconds } from "./Account.ts";
import type { AccountFailure, AppleChallenge, AppleNotification, IssuedSession, VerifiedAppleIdentity } from "./Account.ts";
import { Apple } from "./Apple.ts";

const sessionLifetimeSeconds = 30 * 24 * 60 * 60;
const challengeLifetimeSeconds = 5 * 60;
const unavailable = loggedAs("accounts_d1", () => new AccountUnavailable());

// ── Sign-in challenges ────────────────────────────────────────────────────────

export function beginChallenge(database: D1Database) {
  return Effect.tryPromise({
    try: async () => {
      const challengeID = crypto.randomUUID();
      const nonce = randomSecret();
      const digest = await sha256(nonce);
      await database.prepare(`
        INSERT INTO login_challenges (id, nonce_sha256, expires_at)
        VALUES (?1, ?2, unixepoch() + ?3)
      `).bind(challengeID, digest, challengeLifetimeSeconds).run();

      return { challengeID, nonce };
    },
    catch: unavailable,
  });
}

export function consumeChallenge(database: D1Database, challengeID: string, nonce: string) {
  return Effect.tryPromise({
    try: async () => database.prepare(`
      DELETE FROM login_challenges
      WHERE id = ?1 AND nonce_sha256 = ?2 AND expires_at > unixepoch()
      RETURNING id
    `).bind(challengeID, await sha256(nonce)).first<string>("id"),
    catch: unavailable,
  }).pipe(Effect.flatMap((consumed) => consumed
    ? Effect.void
    : Effect.fail(new AccountUnauthorized())));
}

// ── Sessions ──────────────────────────────────────────────────────────────────

interface IssuedSessionRow {
  readonly account_id: string;
  readonly expires_at: number;
}

export function issueSession(database: D1Database, identity: VerifiedAppleIdentity, encryptedRefreshToken: string) {
  return Effect.tryPromise({
    try: async () => {
      const accountID = crypto.randomUUID();
      const sessionID = crypto.randomUUID();
      const secret = randomSecret();
      const secretDigest = await sha256(secret);

      const results = await database.batch<IssuedSessionRow>([
        database.prepare(`
          INSERT INTO accounts (id)
          SELECT ?1
          WHERE NOT EXISTS (SELECT 1 FROM apple_identities WHERE subject = ?2)
        `).bind(accountID, identity.subject),
        database.prepare(`
          INSERT INTO apple_identities (subject, account_id, refresh_credential, authorized_at)
          SELECT ?1, id, ?2, ?4 FROM accounts WHERE id = ?3
        `).bind(identity.subject, encryptedRefreshToken, accountID, identity.issuedAt),
        database.prepare(`
          UPDATE apple_identities
          SET refresh_credential = ?1, authorized_at = ?3
          WHERE subject = ?2 AND ?3 > valid_after AND ?3 >= authorized_at AND EXISTS (
            SELECT 1 FROM accounts a WHERE a.id = account_id AND a.state = 'active'
          )
        `).bind(encryptedRefreshToken, identity.subject, identity.issuedAt),
        database.prepare(`
          INSERT INTO device_sessions (id, account_id, secret_sha256, expires_at, issued_at)
          SELECT ?1, a.id, ?2, unixepoch() + ?3, ?5
          FROM apple_identities i
          JOIN accounts a ON a.id = i.account_id
          WHERE i.subject = ?4 AND a.state = 'active' AND ?5 > i.valid_after
          RETURNING account_id, expires_at
        `).bind(sessionID, secretDigest, sessionLifetimeSeconds, identity.subject, identity.issuedAt),
      ]);

      const issued = results[3]?.results[0];

      return issued ? {
        accountID: issued.account_id,
        token: `${sessionID}.${secret}`,
        expiresAt: issued.expires_at,
      } : null;
    },
    catch: unavailable,
  }).pipe(Effect.flatMap((session) => session
    ? Effect.succeed(session)
    : Effect.fail(new AccountUnauthorized())));
}

export function revokeSession(database: D1Database, session: Session) {
  return Effect.tryPromise({
    try: () => database.prepare(`
      UPDATE device_sessions SET revoked_at = unixepoch()
      WHERE id = ?1 AND account_id = ?2 AND revoked_at IS NULL
    `).bind(session.sessionID, session.accountID).run(),
    catch: unavailable,
  }).pipe(Effect.asVoid);
}

interface SessionRow {
  readonly account_id: string;
  readonly secret_sha256: string;
}

const bearerPattern = /^([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})\.([A-Za-z0-9_-]{43})$/;
const emptyDigest = "0".repeat(64);

function authenticate(database: D1Database, token: string) {
  const match = bearerPattern.exec(token);
  const sessionID = match?.[1];
  const secret = match?.[2];

  if (!sessionID || !secret) return Effect.fail(new AccountUnauthorized());

  return Effect.tryPromise({
    try: async () => {
      const row = await database.prepare(`
        SELECT s.account_id, s.secret_sha256
        FROM device_sessions s
        JOIN accounts a ON a.id = s.account_id
        WHERE s.id = ?1 AND s.revoked_at IS NULL AND s.expires_at > unixepoch()
          AND a.state = 'active'
      `).bind(sessionID).first<SessionRow>();

      const computed = await sha256(secret);

      const matching = crypto.subtle.timingSafeEqual(
        encodeText(computed),
        encodeText(row?.secret_sha256 ?? emptyDigest),
      );

      return matching && row ? { accountID: row.account_id, sessionID } : null;
    },
    catch: unavailable,
  }).pipe(Effect.flatMap((session) => session
    ? Effect.succeed(session)
    : Effect.fail(new AccountUnauthorized())));
}

// ── Deletion requests ─────────────────────────────────────────────────────────

function requestDeletion(database: D1Database, session: Session) {
  return Effect.tryPromise({
    try: async () => {
      const outcome = await database.batch<{ account_id: string }>([
        database.prepare(`
          INSERT INTO account_deletion_jobs (account_id, next_attempt_at, drain_until)
          SELECT ?1, unixepoch(), unixepoch() + ?3
          WHERE ${activeSessionSql}
          ON CONFLICT (account_id) DO NOTHING
          RETURNING account_id
        `).bind(session.accountID, session.sessionID, deletionDrainSeconds),
        database.prepare(`
          UPDATE accounts SET state = 'deleting'
          WHERE id = ?1 AND EXISTS (SELECT 1 FROM account_deletion_jobs j WHERE j.account_id = accounts.id)
        `).bind(session.accountID),
        database.prepare(`
          UPDATE device_sessions SET revoked_at = unixepoch()
          WHERE account_id = ?1 AND revoked_at IS NULL
            AND EXISTS (SELECT 1 FROM accounts WHERE id = ?1 AND state = 'deleting')
        `).bind(session.accountID),
      ]);

      return outcome[0]?.results[0]?.account_id;
    },
    catch: unavailable,
  }).pipe(Effect.flatMap((accountID) => accountID
    ? Effect.void
    : Effect.fail(new AccountUnauthorized())));
}

// ── Apple server-to-server notifications ──────────────────────────────────────

function revokeAppleConsent(database: D1Database, notification: AppleNotification) {
  return Effect.tryPromise({
    try: () => database.batch([
      database.prepare(`
        UPDATE apple_identities
        SET valid_after = max(valid_after, ?2),
            refresh_credential = CASE WHEN authorized_at <= ?2 THEN NULL ELSE refresh_credential END
        WHERE subject = ?1
      `).bind(notification.subject, notification.eventAt),
      database.prepare(`
        UPDATE device_sessions SET revoked_at = unixepoch()
        WHERE revoked_at IS NULL AND issued_at <= ?2 AND account_id = (
          SELECT account_id FROM apple_identities WHERE subject = ?1
        )
      `).bind(notification.subject, notification.eventAt),
    ]),
    catch: unavailable,
  }).pipe(Effect.asVoid);
}

function requestAppleDeletion(database: D1Database, notification: AppleNotification) {
  return Effect.tryPromise({
    try: () => database.batch([
      database.prepare(`
        INSERT INTO account_deletion_jobs (account_id, next_attempt_at, drain_until, apple_revoked_at)
        SELECT a.id, unixepoch(), unixepoch() + ?3, unixepoch()
        FROM accounts a JOIN apple_identities i ON i.account_id = a.id
        WHERE i.subject = ?1 AND a.created_at <= ?2
        ON CONFLICT (account_id) DO UPDATE SET apple_revoked_at = unixepoch()
      `).bind(notification.subject, notification.eventAt, deletionDrainSeconds),
      database.prepare(`
        UPDATE accounts SET state = 'deleting'
        WHERE id = (SELECT account_id FROM apple_identities WHERE subject = ?1)
          AND created_at <= ?2
      `).bind(notification.subject, notification.eventAt),
      database.prepare(`
        UPDATE device_sessions SET revoked_at = unixepoch()
        WHERE revoked_at IS NULL AND account_id = (
          SELECT a.id FROM accounts a JOIN apple_identities i ON i.account_id = a.id
          WHERE i.subject = ?1 AND a.created_at <= ?2
        )
      `).bind(notification.subject, notification.eventAt),
    ]),
    catch: unavailable,
  }).pipe(Effect.asVoid);
}

export class Accounts extends Context.Service<Accounts, {
  readonly beginChallenge: () => Effect.Effect<typeof AppleChallenge.Type, AccountUnavailable>;
  readonly finishSignIn: (
    challengeID: string,
    identityToken: string,
    authorizationCode: string,
  ) => Effect.Effect<typeof IssuedSession.Type, AccountFailure>;
  readonly receiveAppleNotification: (token: string) => Effect.Effect<void, AccountFailure>;
  readonly authenticate: (deviceToken: string) => Effect.Effect<Session, AccountFailure>;
  readonly revokeSession: (session: Session) => Effect.Effect<void, AccountUnavailable>;
  /** Marks the account deleting, revokes its sessions and queues a deletion job. */
  readonly requestDeletion: (session: Session) => Effect.Effect<void, AccountFailure>;
}>()("better-run/Accounts") {}

/** `Accounts` on D1. Needs an `Apple` layer. */
export const AccountsD1 = (database: () => D1Database) => Layer.effect(Accounts, Effect.gen(function* () {
  const apple = yield* Apple;

  const finishSignIn = Effect.fn("finishSignIn")(function* (
    challengeID: string,
    identityToken: string,
    authorizationCode: string,
  ) {
    const identity = yield* apple.verifyIdentity(identityToken);

    yield* consumeChallenge(database(), challengeID, identity.nonce);

    const credential = yield* apple.exchangeAndSealCredential(identity, authorizationCode);

    return yield* issueSession(database(), identity, credential);
  });

  const receiveAppleNotification = Effect.fn("receiveAppleNotification")(function* (token: string) {
    const notification = yield* apple.verifyNotification(token);

    return yield* Match.value(notification.type).pipe(
      Match.when("consent-revoked", () => revokeAppleConsent(database(), notification)),
      Match.when("account-deleted", () => requestAppleDeletion(database(), notification)),
      Match.orElse(() => Effect.void),
    );
  });

  return {
    beginChallenge: () => beginChallenge(database()),
    finishSignIn,
    receiveAppleNotification,
    authenticate: (token: string) => authenticate(database(), token),
    revokeSession: (session: Session) => revokeSession(database(), session),
    requestDeletion: (session: Session) => requestDeletion(database(), session),
  };
}));
