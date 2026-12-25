import { Clock, Effect, Schema } from "effect";

import { ClientUnavailableError, InvalidAssertionRequestError } from "./ClientContract.ts";
import { curve, PublicKey, signing, thumbprint } from "./ClientKey.ts";
import { decodeBase64Url, decodeText, encodeText } from "./Encoding.ts";
import { loggedAs } from "./Failure.ts";

/** A phone's clock can be a little off. A replayed proof only yields an assertion for the same key. */
const toleranceSeconds = 300;

const Header = Schema.fromJsonString(Schema.Struct({
  typ: Schema.Literal("dpop+jwt"),
  alg: Schema.Literal("ES256"),
  jwk: PublicKey,
}));

const Claims = Schema.fromJsonString(Schema.Struct({
  jti: Schema.NonEmptyString,
  htm: Schema.Literal("POST"),
  htu: Schema.String,
  iat: Schema.Int,
}));

/** Throws for anything but a well-formed DPoP proof. */
function read(proof: string) {
  const [header = "", claims = "", signature = "", ...rest] = proof.split(".");

  if (rest.length > 0) throw new Error("A proof has three parts");

  return {
    jwk: Schema.decodeUnknownSync(Header)(decodeText(decodeBase64Url(header))).jwk,
    claims: Schema.decodeUnknownSync(Claims)(decodeText(decodeBase64Url(claims))),
    signature: decodeBase64Url(signature),
    signed: encodeText(`${header}.${claims}`),
  };
}

/** Verifies an RFC 9449 proof for a POST to `url`, and returns its key's thumbprint. */
export const verifyProof = Effect.fn("DPoPProof.verify")(function* (proof: string, url: string) {
  const invalid = () => new InvalidAssertionRequestError();
  const platformFailure = loggedAs("dpop_proof", () => new ClientUnavailableError());

  const { jwk, claims, signature, signed } = yield* Effect.try({ try: () => read(proof), catch: invalid });

  // A key that isn't a point on the curve can't be imported.
  const key = yield* Effect.tryPromise({
    try: () => crypto.subtle.importKey("jwk", { ...jwk }, curve, false, ["verify"]),
    catch: invalid,
  });

  const genuine = yield* Effect.tryPromise({
    try: () => crypto.subtle.verify(signing, key, signature, signed),
    catch: platformFailure,
  });

  const now = (yield* Clock.currentTimeMillis) / 1_000;

  if (!genuine || claims.htu !== url || Math.abs(now - claims.iat) > toleranceSeconds) return yield* invalid();

  return yield* Effect.tryPromise({ try: () => thumbprint(jwk), catch: platformFailure });
});
