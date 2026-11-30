import { Schema } from "effect";

import { recordingWriteLeaseSeconds } from "../runs/Run.ts";

/** Account deletion waits this long before sweeping recordings, so every write lease has expired. */
export const deletionDrainSeconds = 2 * recordingWriteLeaseSeconds;

export const AppleChallenge = Schema.Struct({ challengeID: Schema.String, nonce: Schema.String });

export const IssuedSession = Schema.Struct({
  accountID: Schema.String,
  token: Schema.String,
  expiresAt: Schema.Int,
});

export class AccountUnauthorized extends Schema.TaggedError<AccountUnauthorized>()("AccountUnauthorized", {}) {}

export class AccountUnavailable extends Schema.TaggedError<AccountUnavailable>()("AccountUnavailable", {}) {}

export type AccountFailure = AccountUnauthorized | AccountUnavailable;

export interface VerifiedAppleIdentity {
  readonly subject: string;
  readonly nonce: string;
  readonly issuedAt: number;
}

export interface AppleNotification {
  readonly type: string;
  readonly subject: string;
  readonly eventAt: number;
}
