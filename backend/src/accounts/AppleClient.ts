import { Schema } from "effect";

import { decodeBase64Url, decodeText, encodeBase64Url, encodeText } from "../shared/Encoding.ts";
import type { VerifiedAppleIdentity } from "./Account.ts";

const issuer = "https://appleid.apple.com";
const tokenEndpoint = `${issuer}/auth/token`;
const revokeEndpoint = `${issuer}/auth/revoke`;
const keyEndpoint = `${issuer}/auth/keys`;
const clockSkewSeconds = 60;
const maxIdentityTokenAgeSeconds = 10 * 60;
const requestTimeoutMilliseconds = 8_000;
const keyCacheSeconds = 60 * 60;
const keyRefetchSeconds = 60;

const AppleHeader = Schema.Struct({
  alg: Schema.Literal("RS256"),
  kid: Schema.NonEmptyString,
});

const AppleKey = Schema.Struct({
  kty: Schema.String,
  kid: Schema.String,
  use: Schema.String,
  alg: Schema.String,
  n: Schema.String,
  e: Schema.String,
});

type AppleKey = typeof AppleKey.Type;

const AppleKeys = Schema.Struct({ keys: Schema.Array(AppleKey) });

const IdentityClaims = Schema.Struct({
  iss: Schema.Literal(issuer),
  aud: Schema.NonEmptyString,
  sub: Schema.NonEmptyString.check(Schema.isMaxLength(255)),
  iat: Schema.Int,
  exp: Schema.Int,
  nonce: Schema.optionalKey(Schema.NonEmptyString),
});

const TokenExchange = Schema.Struct({
  id_token: Schema.NonEmptyString,
  refresh_token: Schema.NonEmptyString,
});

const NotificationEvent = Schema.Struct({
  type: Schema.Literals(["consent-revoked", "account-deleted", "email-enabled", "email-disabled"]),
  sub: Schema.NonEmptyString.check(Schema.isMaxLength(255)),
  event_time: Schema.Int,
});

const NotificationClaims = Schema.Struct({
  iss: Schema.Literal(issuer),
  aud: Schema.NonEmptyString,
  iat: Schema.Int,
  jti: Schema.NonEmptyString,
  events: Schema.Union([NotificationEvent, Schema.fromJsonString(NotificationEvent)]),
});

const AppleErrorBody = Schema.Struct({ error: Schema.String });

export class InvalidAppleCredential extends Error {}

export interface AppleConfiguration {
  readonly clientID: string;
  readonly teamID: string;
  readonly keyID: string;
  readonly privateKey: string;
  readonly tokenEncryptionKey: string;
}

export interface AppleCredentials {
  readonly refreshToken: string;
}

async function requestApple(fetchApple: typeof fetch, endpoint: string, signal: AbortSignal, body?: URLSearchParams) {
  const response = await fetchApple(endpoint, {
    method: body === undefined ? "GET" : "POST",
    body,
    redirect: "manual",
    signal: AbortSignal.any([signal, AbortSignal.timeout(requestTimeoutMilliseconds)]),
  });

  if (response.status >= 300 && response.status < 400) throw new Error("Unexpected redirect from Apple");

  return response;
}

function decodeHeader(encoded: string) {
  try {
    return Schema.decodeUnknownSync(Schema.fromJsonString(AppleHeader))(decodeText(decodeBase64Url(encoded)));
  } catch {
    throw new InvalidAppleCredential();
  }
}

async function fetchKeys(signal: AbortSignal, fetchApple: typeof fetch) {
  const response = await requestApple(fetchApple, keyEndpoint, signal);

  if (!response.ok) throw new Error("Apple identity keys unavailable");

  return Schema.decodeUnknownSync(AppleKeys)(await response.json()).keys;
}

interface CachedKeys {
  readonly keys: ReadonlyArray<AppleKey>;
  readonly fetchedAt: number;
}

// Keyed by fetch function so tests with their own key fixtures never share a cache.
// Holds resolved keys only: Workers must not await a promise created by another request.
const cachedKeys = new WeakMap<typeof fetch, CachedKeys>();

async function refreshKeys(signal: AbortSignal, fetchApple: typeof fetch) {
  const keys = await fetchKeys(signal, fetchApple);

  cachedKeys.set(fetchApple, { keys, fetchedAt: Date.now() / 1000 });

  return keys;
}

/** Apple rotates keys rarely. Refetch on an unknown key ID, at most once per `keyRefetchSeconds`. */
async function findKey(kid: string, signal: AbortSignal, fetchApple: typeof fetch) {
  const matches = (candidate: AppleKey) =>
    candidate.kid === kid && candidate.kty === "RSA" && candidate.alg === "RS256" && candidate.use === "sig";

  const cached = cachedKeys.get(fetchApple);
  const age = cached ? Date.now() / 1000 - cached.fetchedAt : Infinity;
  const keys = cached && age < keyCacheSeconds ? cached.keys : await refreshKeys(signal, fetchApple);
  const key = keys.find(matches);

  if (key || keys !== cached?.keys || age < keyRefetchSeconds) return key;

  return (await refreshKeys(signal, fetchApple)).find(matches);
}

async function verifySignedPayload(token: string, signal: AbortSignal, fetchApple: typeof fetch): Promise<string> {
  const [headerPart, claimsPart, signaturePart, extra] = token.split(".");

  if (!headerPart || !claimsPart || !signaturePart || extra !== undefined) {
    throw new InvalidAppleCredential();
  }

  const header = decodeHeader(headerPart);
  const jwk = await findKey(header.kid, signal, fetchApple);

  if (!jwk) throw new InvalidAppleCredential();

  const verificationKey = await crypto.subtle.importKey(
    "jwk",
    { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: jwk.alg },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );

  try {
    const signature = decodeBase64Url(signaturePart);

    const valid = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      verificationKey,
      signature,
      encodeText(`${headerPart}.${claimsPart}`),
    );

    if (!valid) throw new InvalidAppleCredential();

    return decodeText(decodeBase64Url(claimsPart));
  } catch {
    throw new InvalidAppleCredential();
  }
}

async function verifyClaims(token: string, clientID: string, signal: AbortSignal, fetchApple: typeof fetch) {
  const payload = await verifySignedPayload(token, signal, fetchApple);

  try {
    const claims = Schema.decodeUnknownSync(Schema.fromJsonString(IdentityClaims))(payload);

    const now = Math.floor(Date.now() / 1000);

    if (
      claims.aud !== clientID ||
      claims.exp <= now ||
      claims.exp <= claims.iat ||
      claims.iat > now + clockSkewSeconds ||
      claims.iat < now - maxIdentityTokenAgeSeconds
    ) {
      throw new InvalidAppleCredential();
    }

    return claims;
  } catch {
    throw new InvalidAppleCredential();
  }
}

export async function verifyAppleIdentity(
  token: string,
  clientID: string,
  signal: AbortSignal,
  fetchApple: typeof fetch = fetch,
): Promise<VerifiedAppleIdentity> {
  if (clientID.length === 0) throw new Error("Missing Apple client ID");

  const claims = await verifyClaims(token, clientID, signal, fetchApple);

  if (!claims.nonce) throw new InvalidAppleCredential();

  return { subject: claims.sub, nonce: claims.nonce, issuedAt: claims.iat };
}

export async function verifyAppleNotification(
  token: string,
  clientID: string,
  signal: AbortSignal,
  fetchApple: typeof fetch = fetch,
) {
  if (clientID.length === 0) throw new Error("Missing Apple client ID");

  const payload = await verifySignedPayload(token, signal, fetchApple);

  try {
    const claims = Schema.decodeUnknownSync(Schema.fromJsonString(NotificationClaims))(payload);
    const now = Math.floor(Date.now() / 1000);

    const eventAt = claims.events.event_time > 10_000_000_000
      ? Math.floor(claims.events.event_time / 1_000)
      : claims.events.event_time;

    if (claims.aud !== clientID || claims.iat > now + clockSkewSeconds || eventAt <= 0 || eventAt > now + clockSkewSeconds) {
      throw new InvalidAppleCredential();
    }

    return { type: claims.events.type, subject: claims.events.sub, eventAt };
  } catch {
    throw new InvalidAppleCredential();
  }
}

async function clientSecret(config: AppleConfiguration): Promise<string> {
  if (!config.clientID || !config.teamID || !config.keyID || !config.privateKey) {
    throw new Error("Missing Apple signing configuration");
  }

  const encoded = config.privateKey.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");

  const key = await crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(atob(encoded), (character) => character.charCodeAt(0)),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );

  const now = Math.floor(Date.now() / 1000);
  const header = encodeBase64Url(encodeText(JSON.stringify({ alg: "ES256", kid: config.keyID })));

  const claims = encodeBase64Url(encodeText(JSON.stringify({
    iss: config.teamID,
    iat: now,
    exp: now + 300,
    aud: issuer,
    sub: config.clientID,
  })));

  const content = `${header}.${claims}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encodeText(content));

  return `${content}.${encodeBase64Url(new Uint8Array(signature))}`;
}

export async function exchangeAuthorizationCode(
  config: AppleConfiguration,
  identity: VerifiedAppleIdentity,
  code: string,
  signal: AbortSignal,
  fetchApple: typeof fetch = fetch,
): Promise<AppleCredentials> {
  const response = await requestApple(fetchApple, tokenEndpoint, signal, new URLSearchParams({
    client_id: config.clientID,
    client_secret: await clientSecret(config),
    code,
    grant_type: "authorization_code",
  }));

  if (!response.ok) {
    const error = Schema.decodeUnknownSync(AppleErrorBody)(await response.json());

    if (error.error === "invalid_grant") throw new InvalidAppleCredential();

    throw new Error("Apple token exchange unavailable");
  }

  const exchange = Schema.decodeUnknownSync(TokenExchange)(await response.json());
  const claims = await verifyClaims(exchange.id_token, config.clientID, signal, fetchApple);

  if (claims.sub !== identity.subject || (claims.nonce !== undefined && claims.nonce !== identity.nonce)) {
    throw new InvalidAppleCredential();
  }

  return { refreshToken: exchange.refresh_token };
}

export async function revokeAppleAuthorization(
  config: AppleConfiguration,
  refreshToken: string,
  signal: AbortSignal,
  fetchApple: typeof fetch = fetch,
): Promise<void> {
  const response = await requestApple(fetchApple, revokeEndpoint, signal, new URLSearchParams({
    client_id: config.clientID,
    client_secret: await clientSecret(config),
    token: refreshToken,
    token_type_hint: "refresh_token",
  }));

  if (response.ok) return;

  const error = Schema.decodeUnknownSync(AppleErrorBody)(await response.json());

  if (error.error !== "invalid_grant") throw new Error("Apple authorization revocation unavailable");
}
