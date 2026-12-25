import { Schema } from "effect";

import { encodeBase64Url, encodeText } from "./Encoding.ts";

/** What both the client key and a device's DPoP key are. */
export const curve = { name: "ECDSA", namedCurve: "P-256" };
export const signing = { name: "ECDSA", hash: "SHA-256" };

export const PublicKey = Schema.Struct({
  kty: Schema.Literal("EC"),
  crv: Schema.Literal("P-256"),
  x: Schema.String,
  y: Schema.String,
});

export type PublicKey = typeof PublicKey.Type;

export interface ClientKey {
  readonly privateKey: CryptoKey;
  readonly publicKey: PublicKey;
  readonly kid: string;
}

/** RFC 7638 thumbprint. */
export async function thumbprint(key: PublicKey): Promise<string> {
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
