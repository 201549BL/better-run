import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { Effect } from "effect";
import { Log, LogLevel, Miniflare } from "miniflare";

import { beginChallenge, consumeChallenge, issueSession } from "../src/accounts/Accounts.ts";
import { exchangeAuthorizationCode, InvalidAppleCredential, verifyAppleIdentity, verifyAppleNotification } from "../src/accounts/AppleClient.ts";
import { decryptRefreshToken, encryptRefreshToken, encryptionKey } from "../src/accounts/Apple.ts";
import { encodeBase64Url, encodeText, randomSecret, sha256 } from "../src/shared/Encoding.ts";

const clientID = "no.example.better-run";
const appleIssuer = "https://appleid.apple.com";

async function appleFixture() {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: Uint8Array.of(1, 0, 1), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );

  const key = await crypto.subtle.exportKey("jwk", pair.publicKey);
  const now = Math.floor(Date.now() / 1000);

  async function sign(claims) {
    const header = encodeBase64Url(encodeText(JSON.stringify({ alg: "RS256", kid: "test-apple-key" })));
    const payload = encodeBase64Url(encodeText(JSON.stringify({ iss: appleIssuer, aud: clientID, iat: now, ...claims })));
    const token = `${header}.${payload}`;
    const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, encodeText(token));

    return `${token}.${encodeBase64Url(new Uint8Array(signature))}`;
  }

  function jwks() {
    return Response.json({ keys: [{ ...key, kid: "test-apple-key", alg: "RS256", use: "sig" }] });
  }

  return { sign, jwks, now };
}

test("Apple identity validates the signature, audience, expiry and nonce", async () => {
  const { sign, jwks, now } = await appleFixture();
  const nonce = randomSecret();
  const signal = AbortSignal.timeout(5_000);
  const valid = await sign({ sub: "runner", exp: now + 60, nonce });

  assert.deepEqual(await verifyAppleIdentity(valid, clientID, signal, jwks), {
    subject: "runner", nonce, issuedAt: now,
  });
  await assert.rejects(verifyAppleIdentity(valid, "no.example.other", signal, jwks), InvalidAppleCredential);
  const expired = await sign({ sub: "runner", exp: now - 1, nonce });

  await assert.rejects(verifyAppleIdentity(expired, clientID, signal, jwks), InvalidAppleCredential);
  const unsigned = await sign({ sub: "runner", exp: now + 60 });

  await assert.rejects(verifyAppleIdentity(unsigned, clientID, signal, jwks), InvalidAppleCredential);
  const [header, payload] = valid.split(".");
  const altered = `${header}.${payload}.${randomSecret()}`;

  await assert.rejects(verifyAppleIdentity(altered, clientID, signal, jwks), InvalidAppleCredential);
});

test("Apple code exchange binds the exchanged token to the authorized runner", async () => {
  const { sign, jwks, now } = await appleFixture();
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const signingKey = await crypto.subtle.exportKey("pkcs8", pair.privateKey);
  const privateKey = btoa(Array.from(new Uint8Array(signingKey), (byte) => String.fromCharCode(byte)).join(""));
  const config = { clientID, teamID: "TEAM", keyID: "KEY", privateKey, tokenEncryptionKey: randomSecret() };
  const identity = { subject: "runner", nonce: randomSecret(), issuedAt: now };
  const signal = AbortSignal.timeout(5_000);
  const bound = await sign({ sub: identity.subject, exp: now + 60, nonce: identity.nonce });
  const other = await sign({ sub: "other", exp: now + 60, nonce: identity.nonce });

  const fetchApple = (token) => async (url, options) => {
    if (url === `${appleIssuer}/auth/keys`) return jwks();

    assert.equal(url, `${appleIssuer}/auth/token`);
    assert.equal(options.body.get("code"), "one-use-code");
    assert.equal(options.body.get("client_id"), clientID);
    assert.equal(options.body.get("client_secret").split(".").length, 3);

    return Response.json({ id_token: token, refresh_token: "apple-refresh-token" });
  };

  assert.deepEqual(await exchangeAuthorizationCode(config, identity, "one-use-code", signal, fetchApple(bound)), {
    refreshToken: "apple-refresh-token",
  });
  await assert.rejects(
    exchangeAuthorizationCode(config, identity, "one-use-code", signal, fetchApple(other)),
    InvalidAppleCredential,
  );
});

test("signed Apple notifications decode millisecond timestamps and reject a foreign audience", async () => {
  const { sign, jwks, now } = await appleFixture();

  const token = await sign({
    jti: "consent-revoked",
    events: JSON.stringify({ type: "consent-revoked", sub: "runner", event_time: now * 1_000 }),
  });

  const signal = AbortSignal.timeout(5_000);

  assert.deepEqual(await verifyAppleNotification(token, clientID, signal, jwks), {
    type: "consent-revoked", subject: "runner", eventAt: now,
  });
  await assert.rejects(verifyAppleNotification(token, "no.example.other", signal, jwks), InvalidAppleCredential);
});

test("D1 consumes challenges once and stores only the session digest and sealed Apple credential", async (context) => {
  const worker = new Miniflare({
    workers: [{ config: {
      name: "auth-test",
      compatibilityDate: "2026-11-25",
      manifest: {
        mainModule: "index.js",
        modules: { "index.js": { type: "esm", contents: "export default { fetch() { return new Response() } }" } },
      },
      env: { DB: { type: "d1", id: crypto.randomUUID() } },
    } }],
    enableDevRegistry: false,
    log: new Log(LogLevel.ERROR),
    telemetry: { enabled: false },
    port: 0,
  });

  context.after(() => worker.dispose());
  const database = await worker.getD1Database("DB");
  const migration = await readFile(new URL("../migrations/0001_auth.sql", import.meta.url), "utf8");

  await database.batch(migration.split(";").flatMap((sql) => sql.trim() ? [database.prepare(sql)] : []));
  const challenge = await Effect.runPromise(beginChallenge(database));

  await assert.rejects(Effect.runPromise(consumeChallenge(database, challenge.challengeID, "wrong")));

  const attempts = await Promise.allSettled([
    Effect.runPromise(consumeChallenge(database, challenge.challengeID, challenge.nonce)),
    Effect.runPromise(consumeChallenge(database, challenge.challengeID, challenge.nonce)),
  ]);

  assert.equal(attempts.filter((attempt) => attempt.status === "fulfilled").length, 1);

  const key = await encryptionKey(randomSecret());
  const identity = { subject: "runner", nonce: challenge.nonce, issuedAt: Math.floor(Date.now() / 1000) };
  const refresh = "apple-refresh-token";
  const encrypted = await encryptRefreshToken(key, identity.subject, refresh);
  const first = await Effect.runPromise(issueSession(database, identity, encrypted));
  const second = await Effect.runPromise(issueSession(database, identity, encrypted));

  assert.equal(first.accountID, second.accountID);
  assert.notEqual(first.token, second.token);
  const [sessionID, secret] = first.token.split(".");

  const digest = await database.prepare("SELECT secret_sha256 FROM device_sessions WHERE id = ?")
    .bind(sessionID).first("secret_sha256");

  const stored = await database.prepare("SELECT refresh_credential FROM apple_identities WHERE subject = ?")
    .bind(identity.subject).first("refresh_credential");

  assert.equal(digest, await sha256(secret));
  assert.notEqual(stored, refresh);
  assert.equal(await decryptRefreshToken(key, identity.subject, stored), refresh);
  await assert.rejects(decryptRefreshToken(key, "other-runner", stored));
});
