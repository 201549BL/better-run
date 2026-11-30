import { Context, Schema } from "effect";
import { HttpApiError, HttpApiMiddleware, HttpApiSecurity } from "effect/http-api";

/** An authenticated device session. Every feature that acts on behalf of a user receives one. */
export interface Session {
  readonly accountID: string;
  readonly sessionID: string;
}

/** Provided to handlers behind `RequireSession`. */
export class CurrentSession extends Context.Service<CurrentSession, Session>()("better-run/CurrentSession") {}

/**
 * The session was revoked or its account started deleting after `RequireSession` let the
 * request in. Adapters raise it when their in-statement session check fails.
 */
export class SessionExpired extends Schema.TaggedError<SessionExpired>()("SessionExpired", {}, {
  httpApiStatus: 401,
}) {}

/** Bearer-token middleware declaration. The accounts feature provides the implementation. */
export class RequireSession extends HttpApiMiddleware.Service<RequireSession, {
  provides: CurrentSession;
}>()("better-run/RequireSession", {
  error: [HttpApiError.Unauthorized, HttpApiError.ServiceUnavailable, SessionExpired],
  security: { bearer: HttpApiSecurity.bearer },
}) {}
