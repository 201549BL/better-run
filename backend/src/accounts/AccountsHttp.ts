import { Effect, Layer, Redacted } from "effect";
import { HttpServerRequest, HttpServerResponse } from "effect/http";
import { HttpApiBuilder, HttpApiError } from "effect/http-api";

import { BetterRunApi } from "../Api.ts";
import { loggedAs } from "../shared/Failure.ts";
import { CurrentSession, RequireSession } from "../shared/Session.ts";
import { AccountUnauthorized } from "./Account.ts";
import type { AccountFailure } from "./Account.ts";
import { Accounts } from "./Accounts.ts";
import { RateLimitApple } from "./AccountsApi.ts";

function accountHttpFailure(error: AccountFailure): HttpApiError.Unauthorized | HttpApiError.ServiceUnavailable {
  return error instanceof AccountUnauthorized
    ? new HttpApiError.Unauthorized()
    : new HttpApiError.ServiceUnavailable();
}

// ── Handlers ──────────────────────────────────────────────────────────────────

export const AccountsHttp = HttpApiBuilder.group(BetterRunApi, "accounts", Effect.fn(function* (handlers) {
  const accounts = yield* Accounts;

  return handlers
    .handle("beginApple", () => accounts.beginChallenge().pipe(
      Effect.mapError(() => new HttpApiError.ServiceUnavailable()),
    ))
    .handle("finishApple", ({ payload }) => accounts.finishSignIn(
      payload.challengeID,
      payload.identityToken,
      payload.authorizationCode,
    ).pipe(Effect.mapError(accountHttpFailure)))
    .handle("appleNotification", ({ payload }) =>
      accounts.receiveAppleNotification(payload.payload).pipe(Effect.mapError(accountHttpFailure)),
    )
    .handle("account", () => Effect.map(CurrentSession, (session) => ({ accountID: session.accountID })))
    .handle("revokeSession", () => Effect.flatMap(CurrentSession, (session) =>
      accounts.revokeSession(session).pipe(Effect.mapError(() => new HttpApiError.ServiceUnavailable())),
    ))
    .handle("deleteAccount", () => Effect.flatMap(CurrentSession, (session) =>
      accounts.requestDeletion(session).pipe(Effect.mapError(accountHttpFailure)),
    ));
}));

// ── Middleware ────────────────────────────────────────────────────────────────
// Every feature uses `RequireSession`. Accounts implements it because it owns sessions.

const RequireSessionLive = Layer.effect(RequireSession, Effect.gen(function* () {
  const accounts = yield* Accounts;

  return {
    bearer: (handler, { credential }) =>
      accounts.authenticate(Redacted.value(credential)).pipe(
        Effect.mapError(accountHttpFailure),
        Effect.flatMap((session) => Effect.provideService(handler, CurrentSession, session)),
      ),
  };
}));

const RateLimitAppleLive = (rateLimit: () => RateLimit) =>
  Layer.succeed(RateLimitApple, (handler) => Effect.gen(function* () {
    const request = yield* HttpServerRequest.HttpServerRequest;
    const key = request.headers["cf-connecting-ip"] ?? "local";

    const { success } = yield* Effect.tryPromise({
      try: () => rateLimit().limit({ key }),
      catch: loggedAs("auth_rate_limit", () => new HttpApiError.ServiceUnavailable()),
    });

    if (!success) return HttpServerResponse.empty({ status: 429, headers: { "Retry-After": "60" } });

    return yield* handler;
  }));

export const AccountsMiddleware = (rateLimit: () => RateLimit) =>
  Layer.mergeAll(RateLimitAppleLive(rateLimit), RequireSessionLive);
