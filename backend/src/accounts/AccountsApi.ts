import { Schema } from "effect";
import { HttpApiEndpoint, HttpApiError, HttpApiGroup, HttpApiMiddleware, HttpApiSchema } from "effect/http-api";

import { RequireSession } from "../shared/Session.ts";
import { AppleChallenge, IssuedSession } from "./Account.ts";

export class RateLimitApple extends HttpApiMiddleware.Service<RateLimitApple>()("better-run/RateLimitApple", {
  error: [HttpApiSchema.Empty(429), HttpApiError.ServiceUnavailable],
}) {}

const Account = Schema.Struct({ accountID: Schema.String });

const AppleSignIn = Schema.Struct({
  challengeID: Schema.String.check(Schema.isPattern(/^[a-f0-9-]{36}$/)),
  identityToken: Schema.NonEmptyString.check(Schema.isMaxLength(8_192)),
  authorizationCode: Schema.NonEmptyString.check(Schema.isMaxLength(2_048)),
});

export const AccountsApi = HttpApiGroup.make("accounts").add(
  HttpApiEndpoint.post("beginApple", "/v1/auth/apple/challenge", {
    success: AppleChallenge,
    error: HttpApiError.ServiceUnavailable,
  }).middleware(RateLimitApple),
  HttpApiEndpoint.post("finishApple", "/v1/auth/apple/session", {
    payload: AppleSignIn,
    success: IssuedSession,
    error: [HttpApiError.Unauthorized, HttpApiError.ServiceUnavailable],
  }).middleware(RateLimitApple),
  HttpApiEndpoint.post("appleNotification", "/v1/auth/apple/notifications", {
    payload: Schema.Struct({ payload: Schema.NonEmptyString.check(Schema.isMaxLength(8_192)) }),
    success: HttpApiSchema.Empty(204),
    error: [HttpApiError.Unauthorized, HttpApiError.ServiceUnavailable],
  }),
  HttpApiEndpoint.get("account", "/v1/account", { success: Account })
    .middleware(RequireSession),
  HttpApiEndpoint.delete("revokeSession", "/v1/auth/session", {
    success: HttpApiSchema.Empty(204),
    error: HttpApiError.ServiceUnavailable,
  }).middleware(RequireSession),
  HttpApiEndpoint.delete("deleteAccount", "/v1/account", {
    success: HttpApiSchema.Empty(202),
    error: HttpApiError.ServiceUnavailable,
  }).middleware(RequireSession),
);
