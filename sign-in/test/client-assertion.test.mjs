import assert from "node:assert/strict";
import { generateKeyPairSync, randomUUID, sign, verify } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { Log, LogLevel, Miniflare } from "miniflare";

const origin = "https://better-run.test";
const endpoint = `${origin}/oauth/client-assertion`;
const issuer = "https://bsky.social";
const client = generateKeyPairSync("ec", { namedCurve: "P-256" });
const device = generateKeyPairSync("ec", { namedCurve: "P-256" });

const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const decode = (value) => JSON.parse(Buffer.from(value, "base64url").toString());

async function setup(context, configuration = {}) {
  const contents = await readFile(new URL(
    "../.cloudflare/output/v1/workers/default/bundle/index.js", import.meta.url,
  ), "utf8");

  const values = {
    APPLE_APP_ID: "TEAM123456.test.example.BetterRun",
    CLIENT_ORIGIN: origin,
    CLIENT_PRIVATE_KEY: client.privateKey.export({ type: "pkcs8", format: "pem" }),
    ...configuration,
  };

  const worker = new Miniflare({
    workers: [{ config: {
      name: "client-assertion-test",
      compatibilityDate: "2026-11-25",
      manifest: { mainModule: "index.js", modules: { "index.js": { type: "esm", contents } } },
      env: {
        RATE_LIMIT: { type: "rate-limit", namespace: "773202", simple: { limit: 20, period: 60 } },
        ...Object.fromEntries(Object.entries(values).map(([name, value]) => [name, { type: "json", value }])),
      },
    } }],
    enableDevRegistry: false,
    log: new Log(LogLevel.NONE),
    telemetry: { enabled: false },
    port: 0,
  });

  context.after(() => worker.dispose());

  return worker;
}

function proof({ claims = {}, header = {}, key = device.privateKey } = {}) {
  const { kty, crv, x, y } = device.publicKey.export({ format: "jwk" });

  const content = [
    encode({ typ: "dpop+jwt", alg: "ES256", jwk: { kty, crv, x, y }, ...header }),
    encode({ jti: randomUUID(), htm: "POST", htu: endpoint, iat: Math.floor(Date.now() / 1000), ...claims }),
  ].join(".");

  return `${content}.${sign("sha256", Buffer.from(content), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
}

function requestAssertion(worker, dpop, audience = issuer) {
  return worker.dispatchFetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json", DPoP: dpop },
    body: JSON.stringify({ issuer: audience }),
  });
}

async function thumbprint(key) {
  const { kty, crv, x, y } = key.export({ format: "jwk" });
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify({ crv, kty, x, y })));

  return Buffer.from(digest).toString("base64url");
}

test("the client metadata describes a confidential client and never the private key", async (context) => {
  const worker = await setup(context);
  const response = await worker.dispatchFetch(`${origin}/oauth-client-metadata.json`);
  const metadata = await response.json();

  assert.equal(response.status, 200);
  assert.equal(metadata.client_id, `${origin}/oauth-client-metadata.json`);
  assert.deepEqual(metadata.redirect_uris, [`${origin}/oauth/callback`]);
  assert.equal(metadata.token_endpoint_auth_method, "private_key_jwt");
  assert.equal(metadata.jwks.keys[0].kid, await thumbprint(client.publicKey));
  assert.equal("d" in metadata.jwks.keys[0], false);
  assert.match(metadata.scope, /space:space\.for-my\.ring\?skey=private&/);
  assert.ok(metadata.scope.split(" ").includes("blob:application/vnd.ant.fit"));
});

test("a device gets a 60-second assertion signed by the client key and bound to its own key", async (context) => {
  const worker = await setup(context);
  const response = await requestAssertion(worker, proof());
  const body = await response.json();

  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "private, no-store");

  const [header, claims, signature] = body.client_assertion.split(".");
  const signed = { key: client.publicKey, dsaEncoding: "ieee-p1363" };

  assert.ok(verify("sha256", Buffer.from(`${header}.${claims}`), signed, Buffer.from(signature, "base64url")));

  const { iss, sub, aud, iat, exp, cnf } = decode(claims);

  assert.deepEqual([iss, sub, aud, exp - iat], [body.client_id, body.client_id, issuer, 60]);
  assert.deepEqual(cnf, { jkt: await thumbprint(device.publicKey) });
});

test("bad proofs and issuers are refused", async (context) => {
  const worker = await setup(context);
  const other = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const now = Math.floor(Date.now() / 1000);

  const proofs = {
    "another key signed it": proof({ key: other.privateKey }),
    "it is for another address": proof({ claims: { htu: `${issuer}/oauth/token` } }),
    "it is for another method": proof({ claims: { htm: "GET" } }),
    "it is old": proof({ claims: { iat: now - 3_600 } }),
    "it is not a DPoP proof": proof({ header: { typ: "JWT" } }),
    "it is not a JWT": "nonsense",
    "it has a fourth part": `${proof()}.x`,
    "it is padded": `${proof()}=`,
    "its key is not on the curve": proof({ header: { jwk: { kty: "EC", crv: "P-256", x: "AQ", y: "AQ" } } }),
  };

  for (const [reason, value] of Object.entries(proofs)) {
    const response = await requestAssertion(worker, value);

    assert.equal(response.status, 400, reason);
    // The apps match on this.
    assert.equal(await response.text(), '{"_tag":"InvalidAssertionRequest"}', reason);
  }

  for (const audience of ["http://bsky.social", `${issuer}/oauth/token`, "bsky.social", `${issuer}/`]) {
    assert.equal((await requestAssertion(worker, proof(), audience)).status, 400, audience);
  }
});

test("assertion requests are rate limited", async (context) => {
  const worker = await setup(context);
  const statuses = [];

  for (let attempt = 0; attempt < 21; attempt += 1) statuses.push((await requestAssertion(worker, "nonsense")).status);

  assert.equal(statuses.at(-1), 429);
});

test("a Worker without a client key says it is unavailable", async (context) => {
  const worker = await setup(context, { CLIENT_PRIVATE_KEY: "" });

  const refused = await requestAssertion(worker, proof());

  assert.equal(refused.status, 503);
  assert.equal(await refused.text(), '{"_tag":"ClientUnavailable"}');
  assert.equal((await worker.dispatchFetch(`${origin}/oauth-client-metadata.json`)).status, 503);
});

test("iOS can hand the callback to the app", async (context) => {
  const worker = await setup(context);
  const response = await worker.dispatchFetch(`${origin}/.well-known/apple-app-site-association`);

  assert.match(response.headers.get("content-type"), /^application\/json/);
  assert.deepEqual(await response.json(), { webcredentials: { apps: ["TEAM123456.test.example.BetterRun"] } });
  assert.equal((await worker.dispatchFetch(`${origin}/oauth/callback?code=x`)).status, 200);
});
