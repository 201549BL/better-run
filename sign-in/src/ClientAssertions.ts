import { Context, Effect, Layer } from "effect";

import { loggedAs } from "./Failure.ts";
import {
  assertionPath,
  ClientUnavailable,
  clientMetadata,
  importClientKey,
  InvalidAssertionRequest,
  isIssuer,
  metadataPath,
  signAssertion,
  verifyProof,
} from "./ClientAssertion.ts";
import type { AssertionResponse, ClientMetadata } from "./ClientAssertion.ts";

export interface ClientConfiguration {
  /** The Worker's public HTTPS origin. The client ID derives from it, so changing it signs everyone out. */
  readonly origin: string;
  /** PKCS#8 P-256 key. Hosts pin it to each session, so replacing it signs everyone out. */
  readonly privateKey: string;
}

export class ClientAssertions extends Context.Service<ClientAssertions, {
  readonly metadata: () => Effect.Effect<typeof ClientMetadata.Type, ClientUnavailable>;
  /** Vouches for the device holding the proof's key. */
  readonly assert: (
    proof: string,
    issuer: string,
  ) => Effect.Effect<typeof AssertionResponse.Type, ClientUnavailable | InvalidAssertionRequest>;
}>()("better-run/ClientAssertions") {}

export const ClientAssertionsLive = (configuration: () => ClientConfiguration) => {
  const client = Effect.tryPromise({
    try: async () => {
      const { origin, privateKey } = configuration();

      if (!isIssuer(origin) || !privateKey) throw new Error("Missing atproto client configuration");

      return { origin, key: await importClientKey(privateKey) };
    },
    catch: loggedAs("atproto_client", () => new ClientUnavailable()),
  });

  return Layer.succeed(ClientAssertions, {
    metadata: () => Effect.map(client, ({ origin, key }) => clientMetadata(origin, key)),

    assert: (proof, issuer) => Effect.gen(function* () {
      const { origin, key } = yield* client;
      const now = Math.floor(Date.now() / 1000);

      if (!isIssuer(issuer)) return yield* Effect.fail(new InvalidAssertionRequest());

      const deviceKey = yield* Effect.tryPromise({
        try: () => verifyProof(proof, `${origin}${assertionPath}`, now),
        catch: () => new InvalidAssertionRequest(),
      });

      const clientID = `${origin}${metadataPath}`;

      const assertion = yield* Effect.tryPromise({
        try: () => signAssertion(key, clientID, issuer, deviceKey, now),
        catch: loggedAs("atproto_assertion", () => new ClientUnavailable()),
      });

      return { client_id: clientID, client_assertion: assertion };
    }),
  });
};
