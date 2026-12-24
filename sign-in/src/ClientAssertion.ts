import { Schema } from "effect";

import { decodeBase64Url, decodeText, encodeBase64Url, encodeText, randomSecret } from "./Encoding.ts";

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

// ── Schemas and errors ────────────────────────────────────────────────────────

export const AssertionRequest = Schema.Struct({
  /** The authorization server the assertion is for. */
  issuer: Schema.String.check(Schema.isMaxLength(512)),
});

export const AssertionResponse = Schema.Struct({
  client_id: Schema.String,
  client_assertion: Schema.String,
});

const PublicKey = Schema.Struct({
  kty: Schema.Literal("EC"),
  crv: Schema.Literal("P-256"),
  x: Schema.String,
  y: Schema.String,
});

export type PublicKey = typeof PublicKey.Type;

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

/** The DPoP proof or issuer is unusable. */
export class InvalidAssertionRequest extends Schema.TaggedError<InvalidAssertionRequest>()("InvalidAssertionRequest", {}) {}

/** The client key or origin is missing or unusable. */
export class ClientUnavailable extends Schema.TaggedError<ClientUnavailable>()("ClientUnavailable", {}) {}

// ── Client key ────────────────────────────────────────────────────────────────

const curve = { name: "ECDSA", namedCurve: "P-256" };
const signing = { name: "ECDSA", hash: "SHA-256" };

export interface ClientKey {
  readonly privateKey: CryptoKey;
  readonly publicKey: PublicKey;
  readonly kid: string;
}

/** RFC 7638 thumbprint. */
async function thumbprint(key: PublicKey): Promise<string> {
  const canonical = JSON.stringify({ crv: key.crv, kty: key.kty, x: key.x, y: key.y });

  return encodeBase64Url(new Uint8Array(await crypto.subtle.digest("SHA-256", encodeText(canonical))));
}

/** Imports the P-256 signing key from PKCS#8, as PEM or its base64 body. */
export async function importClientKey(pkcs8: string): Promise<ClientKey> {
  const body = pkcs8.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
  const raw = Uint8Array.from(atob(body), (character) => character.charCodeAt(0));
  const extractable = await crypto.subtle.importKey("pkcs8", raw, curve, true, ["sign"]);
  const { kty, crv, x, y } = Schema.decodeUnknownSync(PublicKey)(await crypto.subtle.exportKey("jwk", extractable));
  const publicKey = { kty, crv, x, y };

  return {
    privateKey: await crypto.subtle.importKey("pkcs8", raw, curve, false, ["sign"]),
    publicKey,
    kid: await thumbprint(publicKey),
  };
}

export function clientMetadata(origin: string, key: ClientKey): typeof ClientMetadata.Type {
  return {
    client_id: `${origin}${metadataPath}`,
    client_name: "Better Run",
    client_uri: origin,
    application_type: "web",
    grant_types: ["authorization_code", "refresh_token"],
    response_types: ["code"],
    redirect_uris: [`${origin}${callbackPath}`],
    scope: clientScope,
    token_endpoint_auth_method: "private_key_jwt",
    token_endpoint_auth_signing_alg: "ES256",
    dpop_bound_access_tokens: true,
    jwks: { keys: [{ ...key.publicKey, kid: key.kid, alg: "ES256", use: "sig" }] },
  };
}

// ── DPoP proof ────────────────────────────────────────────────────────────────

/** A phone's clock can be a little off. A replayed proof only yields an assertion for the same key. */
const proofToleranceSeconds = 300;

const ProofHeader = Schema.fromJsonString(Schema.Struct({
  typ: Schema.Literal("dpop+jwt"),
  alg: Schema.Literal("ES256"),
  jwk: PublicKey,
}));

const ProofClaims = Schema.fromJsonString(Schema.Struct({
  jti: Schema.NonEmptyString,
  htm: Schema.Literal("POST"),
  htu: Schema.String,
  iat: Schema.Int,
}));

/** Verifies an RFC 9449 proof for the assertion endpoint and returns its key's thumbprint. */
export async function verifyProof(proof: string, url: string, nowSeconds: number): Promise<string> {
  try {
    const [header = "", claims = "", signature = "", extra] = proof.split(".");
    const { jwk } = Schema.decodeUnknownSync(ProofHeader)(decodeText(decodeBase64Url(header)));
    const { htu, iat } = Schema.decodeUnknownSync(ProofClaims)(decodeText(decodeBase64Url(claims)));
    const key = await crypto.subtle.importKey("jwk", { ...jwk }, curve, false, ["verify"]);
    const signed = await crypto.subtle.verify(signing, key, decodeBase64Url(signature), encodeText(`${header}.${claims}`));

    if (signed && extra === undefined && htu === url && Math.abs(nowSeconds - iat) <= proofToleranceSeconds) {
      return await thumbprint(jwk);
    }
  } catch {
    // Every malformed proof gets the same answer.
  }

  throw new InvalidAssertionRequest();
}

// ── Assertion ─────────────────────────────────────────────────────────────────

const assertionLifetimeSeconds = 60;

/** An issuer is a bare HTTPS origin. */
export function isIssuer(value: string): boolean {
  return URL.canParse(value) && value.startsWith("https://") && new URL(value).origin === value;
}

/** Signs a `private_key_jwt` assertion bound to the device's DPoP key. */
export async function signAssertion(
  key: ClientKey,
  clientID: string,
  issuer: string,
  deviceKey: string,
  nowSeconds: number,
): Promise<string> {
  const header = { alg: "ES256", kid: key.kid };

  const claims = {
    iss: clientID,
    sub: clientID,
    aud: issuer,
    jti: randomSecret(),
    iat: nowSeconds,
    exp: nowSeconds + assertionLifetimeSeconds,
    cnf: { jkt: deviceKey },
  };

  const content = [header, claims].map((part) => encodeBase64Url(encodeText(JSON.stringify(part)))).join(".");
  const signature = await crypto.subtle.sign(signing, key.privateKey, encodeText(content));

  return `${content}.${encodeBase64Url(new Uint8Array(signature))}`;
}
