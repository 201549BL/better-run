import { Context, Effect, Layer } from "effect";

import { activeSessionSql } from "../shared/ActiveSessionSql.ts";
import { loggedAs } from "../shared/Failure.ts";
import type { Session } from "../shared/Session.ts";
import { GuidanceUnavailable } from "./Guidance.ts";

export class GuidanceBudget extends Context.Service<GuidanceBudget, {
  /**
   * Takes one request from the account's hourly budget. Resolves `false` when the budget is spent
   * or the session is no longer active. Takes the session so the check and the write stay atomic.
   */
  readonly reserve: (session: Session) => Effect.Effect<boolean, GuidanceUnavailable>;
  readonly eraseAccount: (accountID: string) => Effect.Effect<void, GuidanceUnavailable>;
}>()("better-run/GuidanceBudget") {}

const requestsPerHour = 20;

const unavailable = loggedAs("guidance_budget_d1", () => new GuidanceUnavailable());

/** One row per account, reset when the hour changes. */
export function GuidanceBudgetD1(database: () => D1Database) {
  return Layer.succeed(GuidanceBudget, {
    reserve(session) {
      return Effect.tryPromise({
        try: async () => {
          const reservation = await database().prepare(`
            INSERT INTO guidance_budget (account_id, hour, requests)
            SELECT ?1, unixepoch() / 3600, 1
            WHERE ${activeSessionSql}
            ON CONFLICT (account_id) DO UPDATE SET
              hour = excluded.hour,
              requests = CASE WHEN guidance_budget.hour = excluded.hour THEN guidance_budget.requests + 1 ELSE 1 END
            WHERE guidance_budget.hour != excluded.hour OR guidance_budget.requests < ?3
            RETURNING requests
          `).bind(session.accountID, session.sessionID, requestsPerHour).first();

          return reservation !== null;
        },
        catch: unavailable,
      });
    },
    eraseAccount(accountID) {
      return Effect.tryPromise({
        try: () => database().prepare("DELETE FROM guidance_budget WHERE account_id = ?1").bind(accountID).run(),
        catch: unavailable,
      }).pipe(Effect.asVoid);
    },
  });
}
