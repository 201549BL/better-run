import { Context, Effect, Layer, Schema } from "effect";

import { activeSessionSql } from "../shared/ActiveSessionSql.ts";
import { loggedAs } from "../shared/Failure.ts";
import { SessionExpired } from "../shared/Session.ts";
import type { Session } from "../shared/Session.ts";
import { recordingObjectKey, Recordings } from "./Recordings.ts";
import type { RecordingTarget } from "./Recordings.ts";
import {
  encodeCursor,
  fingerprint,
  InvalidRecording,
  InvalidRunRequest,
  maximumRecordingBytes,
  parseCursor,
  RecordingAlreadyExists,
  recordingWriteLeaseSeconds,
  RunConflict,
  RunDeleted,
  RunDetail,
  RunHistory,
  RunNotFound,
  RunsUnavailable,
  RunSizeLimit,
  RunSummary,
  SavedReceipt,
  UploadRequired,
} from "./Run.ts";
import type { HistoryCursor, RunDeclaration, RunID } from "./Run.ts";

export interface RecordingUpload {
  readonly body: ReadableStream<Uint8Array>;
  readonly declaredLength: number | null;
  readonly signal: AbortSignal;
}

interface Reservation {
  readonly declarationSha256: string;
  readonly savedAt: number | null;
  readonly recording: RecordingTarget;
}

interface RunRow {
  readonly object_key: string;
  readonly recording_sha256: string;
  readonly recording_bytes: number;
  readonly declaration_sha256: string;
  readonly saved_at: number | null;
}

interface RunDeletion {
  readonly accountID: string;
  readonly runId: RunID;
  readonly claimedUntil: number;
}

const pageSize = 40;
const deletionsPerPass = 8;
const deletionRetrySeconds = 2 * recordingWriteLeaseSeconds;

const decodeDetail = Schema.decodeUnknownEffect(Schema.fromJsonString(RunDetail));
const decodeSummary = Schema.decodeUnknownEffect(Schema.fromJsonString(RunSummary));

const unavailable = loggedAs("runs_d1", () => new RunsUnavailable());

function receipt(runId: RunID, recordingSha256: string, savedAt: number) {
  return SavedReceipt.make({ status: "saved", runId, recordingSha256, savedAt });
}

/**
 * Every statement checks `activeSessionSql` alongside its read or write, so a revoked
 * session or a deleting account cannot race a save.
 */
function makeRuns(database: () => D1Database) {
  return Effect.gen(function* () {
    const recordings = yield* Recordings;

    function query<A>(execute: () => Promise<A>) {
      return Effect.tryPromise({ try: execute, catch: unavailable });
    }

    function requireSession(session: Session) {
      return Effect.gen(function* () {
        const active = yield* query(() => database().prepare(`SELECT ${activeSessionSql} AS active`)
          .bind(session.accountID, session.sessionID).first<number>("active"));

        if (!active) return yield* new SessionExpired();
      });
    }

    function reservation(session: Session, runId: RunID) {
      return Effect.gen(function* () {
        const row = yield* query(() => database().prepare(`
          SELECT declaration_sha256, saved_at, object_key, recording_sha256, recording_bytes
          FROM runs WHERE account_id = ?1 AND run_id = ?3 AND ${activeSessionSql}
        `).bind(session.accountID, session.sessionID, runId).first<RunRow>());

        if (!row) {
          yield* requireSession(session);

          return yield* new RunNotFound();
        }

        const found: Reservation = {
          declarationSha256: row.declaration_sha256,
          savedAt: row.saved_at,
          recording: { objectKey: row.object_key, sha256: row.recording_sha256, byteCount: row.recording_bytes },
        };

        return found;
      });
    }

    function writeReservation(session: Session, runId: RunID) {
      return reservation(session, runId).pipe(Effect.catchTag("RunNotFound", (error) =>
        Effect.gen(function* () {
          const deleted = yield* query(() => database().prepare(`
            SELECT 1 FROM run_deletions WHERE account_id = ?1 AND run_id = ?3 AND ${activeSessionSql}
          `).bind(session.accountID, session.sessionID, runId).first());

          if (deleted !== null) return yield* new RunDeleted();

          return yield* error;
        }),
      ));
    }

    function reservationAfterWrite(session: Session, runId: RunID) {
      return writeReservation(session, runId).pipe(
        Effect.catchTag("RunNotFound", () => Effect.fail(new RunsUnavailable())),
      );
    }

    function reserve(session: Session, runId: RunID, declaration: RunDeclaration, declarationSha256: string) {
      const detail = declaration.detail;

      const summary = RunSummary.make({
        runId,
        startedAtMs: detail.startedAtMs,
        activeSeconds: detail.activeSeconds,
        distanceMetres: detail.distanceMetres,
        secondsPerKilometre: detail.secondsPerKilometre,
      });

      return Effect.gen(function* () {
        yield* query(() => database().prepare(`
          INSERT INTO runs (account_id, run_id, declaration_sha256, recording_sha256, recording_bytes,
            recording_format, object_key, started_at_ms, summary_json, detail_json)
          SELECT ?1, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11 WHERE ${activeSessionSql}
            AND NOT EXISTS (SELECT 1 FROM run_deletions WHERE account_id = ?1 AND run_id = ?3)
          ON CONFLICT (account_id, run_id) DO NOTHING
        `).bind(
          session.accountID,
          session.sessionID,
          runId,
          declarationSha256,
          declaration.recordingSha256,
          declaration.recordingBytes,
          declaration.recordingFormat,
          recordingObjectKey(session.accountID, runId),
          detail.startedAtMs,
          JSON.stringify(summary),
          JSON.stringify(detail),
        ).run());

        return yield* reservationAfterWrite(session, runId);
      });
    }

    /** Makes the run visible. Replaying a finished save returns the original `savedAt`. */
    function commit(session: Session, runId: RunID, recording: RecordingTarget) {
      return Effect.gen(function* () {
        const savedAt = yield* query(() => database().prepare(`
          UPDATE runs SET saved_at = unixepoch()
          WHERE account_id = ?1 AND run_id = ?3 AND saved_at IS NULL
            AND object_key = ?4 AND recording_sha256 = ?5 AND recording_bytes = ?6
            AND ${activeSessionSql}
          RETURNING saved_at
        `).bind(
          session.accountID,
          session.sessionID,
          runId,
          recording.objectKey,
          recording.sha256,
          recording.byteCount,
        ).first<number>("saved_at"));

        if (savedAt !== null) return savedAt;

        const previous = yield* reservationAfterWrite(session, runId);

        if (previous.savedAt === null) return yield* new RunsUnavailable();

        return previous.savedAt;
      });
    }

    /** Deletion and finalization both fence a request that previously read a pending reservation. */
    function beginRecordingWrite(session: Session, runId: RunID) {
      return Effect.gen(function* () {
        const leaseID = crypto.randomUUID();

        const lease = yield* query(() => database().prepare(`
          INSERT INTO recording_writes (id, account_id, expires_at)
          SELECT ?3, ?1, unixepoch() + ?4 WHERE ${activeSessionSql}
            AND EXISTS (SELECT 1 FROM runs WHERE account_id = ?1 AND run_id = ?5 AND saved_at IS NULL)
          RETURNING id
        `).bind(session.accountID, session.sessionID, leaseID, recordingWriteLeaseSeconds, runId).first<string>("id"));

        if (lease !== null) return lease;

        const latest = yield* writeReservation(session, runId);

        if (latest.savedAt !== null) return yield* new RecordingAlreadyExists();

        return yield* new RunsUnavailable();
      });
    }

    function endRecordingWrite(leaseID: string) {
      return query(() => database().prepare("DELETE FROM recording_writes WHERE id = ?").bind(leaseID).run())
        .pipe(Effect.asVoid);
    }

    function queueDeletion(session: Session, runId: RunID) {
      return query(async () => {
        const db = database();
        const { accountID, sessionID } = session;

        const [, , receipt] = await db.batch([
          db.prepare(`
            INSERT INTO run_deletions (account_id, run_id, next_attempt_at)
            SELECT account_id, run_id, unixepoch() + ?4 FROM runs
            WHERE account_id = ?1 AND run_id = ?3 AND saved_at IS NOT NULL AND ${activeSessionSql}
            ON CONFLICT (account_id, run_id) DO NOTHING
          `).bind(accountID, sessionID, runId, recordingWriteLeaseSeconds),
          // The tombstone authorizes removal even if the session expires between batch statements.
          db.prepare(`
            DELETE FROM runs WHERE account_id = ?1 AND run_id = ?2 AND saved_at IS NOT NULL
              AND EXISTS (SELECT 1 FROM run_deletions WHERE account_id = ?1 AND run_id = ?2)
          `).bind(accountID, runId),
          db.prepare(`
            SELECT 1 FROM run_deletions WHERE account_id = ?1 AND run_id = ?3 AND ${activeSessionSql}
          `).bind(accountID, sessionID, runId),
        ]);

        return receipt?.results[0] !== undefined;
      });
    }

    function sweepDeletedRecordings() {
      return Effect.gen(function* () {
        const due = yield* query(() => database().prepare(`
          UPDATE run_deletions SET next_attempt_at = unixepoch() + ?1
          WHERE (account_id, run_id) IN (
            SELECT deletion.account_id, deletion.run_id FROM run_deletions deletion
            JOIN accounts ON accounts.id = deletion.account_id
            WHERE accounts.state = 'active' AND deletion.next_attempt_at <= unixepoch()
              AND NOT EXISTS (
                SELECT 1 FROM recording_writes w
                WHERE w.account_id = deletion.account_id AND w.expires_at > unixepoch()
              )
            ORDER BY deletion.next_attempt_at LIMIT ?2
          )
          RETURNING account_id AS accountID, run_id AS runId, next_attempt_at AS claimedUntil
        `).bind(deletionRetrySeconds, deletionsPerPass).all<RunDeletion>());

        yield* Effect.forEach(due.results, ({ accountID, runId, claimedUntil }) => recordings.remove(accountID, runId).pipe(
          // Sweep once more in case an upload whose response was lost completed near the drain boundary.
          Effect.andThen(query(() => database().prepare(`
            UPDATE run_deletions
            SET next_attempt_at = CASE WHEN recording_removed_at IS NULL THEN unixepoch() + ?4 ELSE NULL END,
              recording_removed_at = coalesce(recording_removed_at, unixepoch())
            WHERE account_id = ?1 AND run_id = ?2 AND next_attempt_at = ?3
          `).bind(accountID, runId, claimedUntil, recordingWriteLeaseSeconds).run())),
          Effect.ignore,
        ), { discard: true });
      });
    }

    function listPage(session: Session, cursor: HistoryCursor | null) {
      return Effect.gen(function* () {
        const seek = cursor === null ? "" : "AND (started_at_ms, run_id) < (?4, ?5)";

        const sql = `
          SELECT summary_json FROM runs
          WHERE account_id = ?1 AND saved_at IS NOT NULL AND ${activeSessionSql} ${seek}
          ORDER BY started_at_ms DESC, run_id DESC LIMIT ?3
        `;

        const parameters = [session.accountID, session.sessionID, pageSize + 1];

        if (cursor !== null) parameters.push(cursor.startedAtMs, cursor.runId);

        const result = yield* query(() => database().prepare(sql).bind(...parameters).all<{
          readonly summary_json: string;
        }>());

        if (result.results.length === 0) yield* requireSession(session);

        const items = yield* Effect.forEach(result.results.slice(0, pageSize), (row) =>
          decodeSummary(row.summary_json).pipe(Effect.mapError(unavailable)),
        );

        return { items, hasMore: result.results.length > pageSize };
      });
    }

    return {
      declareSave: Effect.fn("Runs.declareSave")(function* (
        session: Session,
        runId: RunID,
        declaration: RunDeclaration,
      ) {
        if (declaration.recordingBytes > maximumRecordingBytes) return yield* new RunSizeLimit();

        const hash = yield* fingerprint(declaration);
        const reserved = yield* reserve(session, runId, declaration, hash);

        if (reserved.declarationSha256 !== hash) return yield* new RunConflict();

        const exists = yield* recordings.exists(reserved.recording);

        if (!exists) {
          if (reserved.savedAt !== null) return yield* new RunsUnavailable();

          return UploadRequired.make({ status: "upload_required" });
        }

        // The update also checks session validity when replaying a finished upload.
        const savedAt = yield* commit(session, runId, reserved.recording);

        return receipt(runId, reserved.recording.sha256, savedAt);
      }),
      uploadRecording: Effect.fn("Runs.uploadRecording")(function* (
        session: Session,
        runId: RunID,
        input: Effect.Effect<RecordingUpload, InvalidRunRequest>,
      ) {
        const reserved = yield* writeReservation(session, runId);

        if (reserved.savedAt !== null) return yield* new RecordingAlreadyExists();

        yield* Effect.acquireUseRelease(
          beginRecordingWrite(session, runId),
          () => Effect.gen(function* () {
            const upload = yield* input;

            if (upload.declaredLength !== null) {
              if (upload.declaredLength > maximumRecordingBytes) return yield* new RunSizeLimit();

              if (upload.declaredLength !== reserved.recording.byteCount) return yield* new InvalidRecording();
            }

            yield* recordings.put(reserved.recording, upload.body, upload.signal);
          }).pipe(Effect.uninterruptible),
          (leaseID) => endRecordingWrite(leaseID).pipe(Effect.ignore),
        );

        const savedAt = yield* commit(session, runId, reserved.recording);

        return receipt(runId, reserved.recording.sha256, savedAt);
      }),
      getSavedRun: Effect.fn("Runs.getSavedRun")(function* (session: Session, runId: RunID) {
        const detailJson = yield* query(() => database().prepare(`
          SELECT detail_json FROM runs
          WHERE account_id = ?1 AND run_id = ?3 AND saved_at IS NOT NULL AND ${activeSessionSql}
        `).bind(session.accountID, session.sessionID, runId).first<string>("detail_json"));

        if (detailJson === null) {
          yield* requireSession(session);

          return yield* new RunNotFound();
        }

        const detail = yield* decodeDetail(detailJson).pipe(Effect.mapError(unavailable));

        return { runId, detail };
      }),
      deleteRun: Effect.fn("Runs.deleteRun")(function* (session: Session, runId: RunID) {
        if (yield* queueDeletion(session, runId)) return;

        yield* requireSession(session);

        return yield* new RunNotFound();
      }),
      listRuns: Effect.fn("Runs.listRuns")(function* (session: Session, cursor: string | undefined) {
        const starting = cursor === undefined ? null : yield* parseCursor(cursor);
        const { items, hasMore } = yield* listPage(session, starting);
        const last = items.at(-1);

        return RunHistory.make({
          items,
          nextCursor: last && hasMore ? encodeCursor(last) : null,
        });
      }),
      exportRecording: Effect.fn("Runs.exportRecording")(function* (session: Session, runId: RunID) {
        const reserved = yield* reservation(session, runId);

        if (reserved.savedAt === null) return yield* new RunNotFound();

        return yield* recordings.download(reserved.recording);
      }),
      sweepDeletedRecordings,
      // Account deletion. The job sweeps recordings only once no write lease is open.

      /** Resolves `true` while more recordings may remain. */
      sweepAccountRecordings: (accountID: string) => recordings.sweepAccount(accountID),
      hasOpenWrites: (accountID: string) => query(() => database().prepare(`
        SELECT 1 FROM recording_writes WHERE account_id = ?1 AND expires_at > unixepoch() LIMIT 1
      `).bind(accountID).first()).pipe(Effect.map((lease) => lease !== null)),
      eraseAccount: (accountID: string) => query(async () => {
        const db = database();

        await db.batch([
          db.prepare("DELETE FROM runs WHERE account_id = ?1").bind(accountID),
          db.prepare("DELETE FROM run_deletions WHERE account_id = ?1").bind(accountID),
        ]);
      }),
      /** Removes a bounded batch of expired write leases. */
      cleanExpiredWrites: () => query(() => database().prepare(`
        DELETE FROM recording_writes WHERE id IN (
          SELECT id FROM recording_writes WHERE expires_at <= unixepoch() LIMIT 200
        )
      `).run()).pipe(Effect.asVoid),
    };
  });
}

export class Runs extends Context.Service<Runs, Effect.Success<ReturnType<typeof makeRuns>>>()("better-run/Runs") {}

/** `Runs` on D1. Needs a `Recordings` layer. */
export function RunsD1(database: () => D1Database) {
  return Layer.effect(Runs, makeRuns(database));
}
