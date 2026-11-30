import { Context, Effect, Layer } from "effect";

import { decodeBase64Url, decodeText, encodeBase64Url, encodeText } from "../shared/Encoding.ts";
import { logFailure } from "../shared/Failure.ts";
import { AccountUnauthorized, AccountUnavailable } from "./Account.ts";
import type { AccountFailure, AppleNotification, VerifiedAppleIdentity } from "./Account.ts";
import {
  exchangeAuthorizationCode,
  InvalidAppleCredential,
  revokeAppleAuthorization,
  verifyAppleIdentity,
  verifyAppleNotification,
} from "./AppleClient.ts";
import type { AppleConfiguration } from "./AppleClient.ts";

export class Apple extends Context.Service<Apple, {
  readonly verifyIdentity: (identityToken: string) => Effect.Effect<VerifiedAppleIdentity, AccountFailure>;
  /** Exchanges the authorization code and returns the refresh token sealed for storage. */
  readonly exchangeAndSealCredential: (identity: VerifiedAppleIdentity, code: string) => Effect.Effect<string, AccountFailure>;
  readonly verifyNotification: (token: string) => Effect.Effect<AppleNotification, AccountFailure>;
  /** Unseals a stored refresh token and revokes it with Apple. Used by the deletion job. */
  readonly revokeCredential: (subject: string, encryptedToken: string) => Effect.Effect<void, AccountUnavailable>;
}>()("better-run/Apple") {}

/** AES-GCM sealing for Apple refresh tokens at rest. The Apple subject is bound as additional data. */

export async function encryptionKey(encoded: string): Promise<CryptoKey> {
  const raw = decodeBase64Url(encoded);

  if (raw.byteLength !== 32) throw new Error("Invalid Apple credential encryption key");

  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
}

export async function encryptRefreshToken(key: CryptoKey, subject: string, token: string): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));

  const ciphertext = new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: encodeText(subject) },
    key,
    encodeText(token),
  ));

  return `${encodeBase64Url(iv)}.${encodeBase64Url(ciphertext)}`;
}

export async function decryptRefreshToken(key: CryptoKey, subject: string, encrypted: string): Promise<string> {
  const [iv, ciphertext, extra] = encrypted.split(".");

  if (!iv || !ciphertext || extra !== undefined) throw new Error("Invalid encrypted Apple credential");

  return decodeText(await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: decodeBase64Url(iv), additionalData: encodeText(subject) },
    key,
    decodeBase64Url(ciphertext),
  ));
}

function toAccountFailure(cause: unknown) {
  if (cause instanceof InvalidAppleCredential) return new AccountUnauthorized();

  logFailure("apple", cause);

  return new AccountUnavailable();
}

export const AppleLive = (configuration: () => AppleConfiguration) => Layer.succeed(Apple, {
  verifyIdentity: (token) => Effect.tryPromise({
    try: (signal) => verifyAppleIdentity(token, configuration().clientID, signal),
    catch: toAccountFailure,
  }),
  verifyNotification: (token) => Effect.tryPromise({
    try: (signal) => verifyAppleNotification(token, configuration().clientID, signal),
    catch: toAccountFailure,
  }),
  exchangeAndSealCredential: (identity, code) => Effect.tryPromise({
    try: async (signal) => {
      const config = configuration();
      const key = await encryptionKey(config.tokenEncryptionKey);
      const credential = await exchangeAuthorizationCode(config, identity, code, signal);

      return encryptRefreshToken(key, identity.subject, credential.refreshToken);
    },
    catch: toAccountFailure,
  }),
  revokeCredential: (subject, encryptedToken) => Effect.tryPromise({
    try: async () => {
      const config = configuration();
      const key = await encryptionKey(config.tokenEncryptionKey);
      const token = await decryptRefreshToken(key, subject, encryptedToken);

      await revokeAppleAuthorization(config, token, AbortSignal.timeout(10_000));
    },
    catch: (cause) => {
      logFailure("apple_revoke", cause);

      return new AccountUnavailable();
    },
  }),
});
