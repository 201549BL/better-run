import { Schema } from "effect";
import { HttpApi, HttpApiEndpoint, HttpApiError, HttpApiGroup, HttpApiMiddleware, HttpApiSchema } from "effect/http-api";

import {
  assertionPath,
  AssertionRequest,
  AssertionResponse,
  callbackPath,
  ClientMetadata,
  ClientUnavailableError,
  InvalidAssertionRequestError,
  metadataPath,
} from "./ClientContract.ts";

export class RateLimitAssertions extends HttpApiMiddleware.Service<RateLimitAssertions>()("better-run/RateLimitAssertions", {
  error: [HttpApiSchema.Empty(429), HttpApiError.ServiceUnavailable],
}) {}

const Unavailable = ClientUnavailableError.pipe(HttpApiSchema.status(503));

/** Lets iOS hand the callback URL straight to Better Run. */
const AppSiteAssociation = Schema.Struct({
  webcredentials: Schema.Struct({ apps: Schema.Array(Schema.String) }),
});

/** The whole public HTTP contract. */
export const SignInApi = HttpApi.make("BetterRunSignIn").add(HttpApiGroup.make("oauth").add(
  HttpApiEndpoint.get("metadata", metadataPath, { success: ClientMetadata, error: Unavailable }),
  HttpApiEndpoint.post("assert", assertionPath, {
    headers: { dpop: Schema.NonEmptyString.check(Schema.isMaxLength(4_096)) },
    payload: AssertionRequest,
    success: AssertionResponse,
    error: [InvalidAssertionRequestError.pipe(HttpApiSchema.status(400)), Unavailable],
  }).middleware(RateLimitAssertions),
  HttpApiEndpoint.get("callback", callbackPath, { success: Schema.String.pipe(HttpApiSchema.asText({ contentType: "text/plain; charset=utf-8" })) }),
  HttpApiEndpoint.get("appSiteAssociation", "/.well-known/apple-app-site-association", { success: AppSiteAssociation }),
));
