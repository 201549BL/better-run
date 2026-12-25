import { Schema } from "effect";

import { PublicKey } from "./ClientKey.ts";

/**
 * Better Run's identity as a confidential atproto OAuth client. The Worker holds the client key
 * and signs short-lived assertions. Tokens and DPoP keys stay on the device that signed in.
 * https://atproto.com/specs/oauth
 * https://github.com/bluesky-social/proposals/tree/main/0010-client-assertion-backend
 */

export const metadataPath = "/oauth-client-metadata.json";
export const assertionPath = "/oauth/client-assertion";
export const callbackPath = "/oauth/callback";

const ringType = "space.for-my.ring";
const ringKey = "private";
const activityCollection = "space.for-my.activity";
const recordingCollection = "app.better-run.recording";

/** Read and write runs in the private ring, create the ring, and upload recordings. */
export const clientScope = [
  "atproto",
  `space:${ringType}?skey=${ringKey}&collection=${recordingCollection}&collection=${activityCollection}&manage=create`,
  "blob:application/vnd.ant.fit",
].join(" ");

export const AssertionRequest = Schema.Struct({
  /** The authorization server the assertion is for. */
  issuer: Schema.String.check(Schema.isMaxLength(512)),
});

export const AssertionResponse = Schema.Struct({
  client_id: Schema.String,
  client_assertion: Schema.String,
});

export const ClientMetadata = Schema.Struct({
  client_id: Schema.String,
  client_name: Schema.String,
  client_uri: Schema.String,
  application_type: Schema.Literal("web"),
  grant_types: Schema.Array(Schema.String),
  response_types: Schema.Array(Schema.String),
  redirect_uris: Schema.Array(Schema.String),
  scope: Schema.String,
  token_endpoint_auth_method: Schema.Literal("private_key_jwt"),
  token_endpoint_auth_signing_alg: Schema.Literal("ES256"),
  dpop_bound_access_tokens: Schema.Boolean,
  jwks: Schema.Struct({
    keys: Schema.Array(Schema.Struct({
      ...PublicKey.fields,
      kid: Schema.String,
      alg: Schema.Literal("ES256"),
      use: Schema.Literal("sig"),
    })),
  }),
});

// Clients can see the tags, so they never change.

/** The DPoP proof or issuer is unusable. */
export class InvalidAssertionRequestError
  extends Schema.TaggedError<InvalidAssertionRequestError>()("InvalidAssertionRequest", {}) {}

/** The client key or origin is missing or unusable, or the platform failed. */
export class ClientUnavailableError extends Schema.TaggedError<ClientUnavailableError>()("ClientUnavailable", {}) {}
