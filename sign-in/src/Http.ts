import { Effect, Layer } from "effect";
import { HttpServerRequest, HttpServerResponse } from "effect/http";
import { HttpApiBuilder, HttpApiError } from "effect/http-api";

import { RateLimitAssertions, SignInApi } from "./Api.ts";
import { ClientAssertions } from "./ClientAssertions.ts";
import { loggedAs } from "./Failure.ts";

export const OAuthHttp = (appleAppID: () => string) =>
  HttpApiBuilder.group(SignInApi, "oauth", Effect.fn(function* (handlers) {
    const assertions = yield* ClientAssertions;

    return handlers
      .handle("metadata", () => assertions.metadata())
      .handle("assert", ({ headers, payload }) => assertions.assert(headers.dpop, payload.issuer))
      // iOS takes this redirect before it loads. The page is only seen when it doesn't.
      .handle("callback", () => Effect.succeed("Return to Better Run to finish signing in."))
      .handle("appSiteAssociation", () => Effect.sync(() => ({ webcredentials: { apps: [appleAppID()] } })));
  }));

export const AssertionsRateLimit = (rateLimit: () => RateLimit) =>
  Layer.succeed(RateLimitAssertions, (handler) => Effect.gen(function* () {
    const request = yield* HttpServerRequest.HttpServerRequest;
    const key = `oauth:${request.headers["cf-connecting-ip"] ?? "local"}`;

    const { success } = yield* Effect.tryPromise({
      try: () => rateLimit().limit({ key }),
      catch: loggedAs("assertion_rate_limit", () => new HttpApiError.ServiceUnavailable()),
    });

    if (!success) return HttpServerResponse.empty({ status: 429, headers: { "Retry-After": "60" } });

    return yield* handler;
  }));
