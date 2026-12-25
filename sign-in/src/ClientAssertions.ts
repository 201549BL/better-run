import { Clock, Context, Effect, Layer } from "effect";

import {
  assertionPath,
  callbackPath,
  clientScope,
  ClientUnavailableError,
  InvalidAssertionRequestError,
  metadataPath,
} from "./ClientContract.ts";
import type { AssertionResponse, ClientMetadata } from "./ClientContract.ts";
import { importClientKey, signing } from "./ClientKey.ts";
import type { ClientKey } from "./ClientKey.ts";
import { verifyProof } from "./DPoPProof.ts";
import { encodeBase64Url, encodeText, randomSecret } from "./Encoding.ts";
import { loggedAs } from "./Failure.ts";

const assertionLifetimeSeconds = 60;

export interface ClientConfiguration {
  /** The Worker's public HTTPS origin. The client ID derives from it, so changing it signs everyone out. */
  readonly origin: string;
  /** PKCS#8 P-256 key. Hosts pin it to each session, so replacing it signs everyone out. */
  readonly privateKey: string;
}

export class ClientAssertions extends Context.Service<ClientAssertions, {
  readonly metadata: () => Effect.Effect<typeof ClientMetadata.Type, ClientUnavailableError>;
  /** Vouches for the device holding the proof's key. */
  readonly assert: (
    proof: string,
    issuer: string,
  ) => Effect.Effect<typeof AssertionResponse.Type, ClientUnavailableError | InvalidAssertionRequestError>;
}>()("better-run/ClientAssertions") {
  static readonly layer = (configuration: () => ClientConfiguration) => {
    const client = Effect.tryPromise({
      try: async () => {
        const { origin, privateKey } = configuration();

        if (!isIssuer(origin) || !privateKey) throw new Error("Missing atproto client configuration");

        return { origin, key: await importClientKey(privateKey) };
      },
      catch: loggedAs("atproto_client", () => new ClientUnavailableError()),
    });

    return Layer.succeed(ClientAssertions, {
      metadata: Effect.fn("ClientAssertions.metadata")(function* () {
        const { origin, key } = yield* client;

        return clientMetadata(origin, key);
      }),

      assert: Effect.fn("ClientAssertions.assert")(function* (proof, issuer) {
        const { origin, key } = yield* client;

        if (!isIssuer(issuer)) return yield* new InvalidAssertionRequestError();

        const deviceKey = yield* verifyProof(proof, `${origin}${assertionPath}`);
        const clientID = `${origin}${metadataPath}`;
        const now = Math.floor((yield* Clock.currentTimeMillis) / 1_000);

        const assertion = yield* Effect.tryPromise({
          try: () => signAssertion(key, clientID, issuer, deviceKey, now),
          catch: loggedAs("atproto_assertion", () => new ClientUnavailableError()),
        });

        return { client_id: clientID, client_assertion: assertion };
      }),
    });
  };
}

/** An issuer is a bare HTTPS origin. */
function isIssuer(value: string): boolean {
  return URL.canParse(value) && value.startsWith("https://") && new URL(value).origin === value;
}

function clientMetadata(origin: string, key: ClientKey): typeof ClientMetadata.Type {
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

/** Signs a `private_key_jwt` assertion bound to the device's DPoP key. */
async function signAssertion(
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
