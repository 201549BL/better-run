import { Effect, Schema } from "effect";

import { decodeBase64Url, decodeText, encodeBase64Url, encodeText, sha256 } from "../shared/Encoding.ts";

export const maximumRecordingBytes = 64 * 1024 * 1024;

/** How long R2 may take to store one upload before it is aborted. */
export const recordingUploadTimeoutSeconds = 4 * 60;

/**
 * How long an upload's write lease lasts. It outlives the upload timeout, so a lease
 * always covers an upload that may still be writing to R2.
 */
export const recordingWriteLeaseSeconds = recordingUploadTimeoutSeconds + 60;

export const RunID = Schema.String.check(
  Schema.isPattern(/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/),
).pipe(Schema.brand("RunID"));

export type RunID = typeof RunID.Type;

const SHA256 = Schema.String.check(Schema.isPattern(/^[a-f0-9]{64}$/));
const Nonnegative = Schema.Number.check(Schema.isFinite(), Schema.isGreaterThanOrEqualTo(0));
const Positive = Schema.Number.check(Schema.isFinite(), Schema.isGreaterThan(0));

const SafeInteger = Schema.Int.check(
  Schema.isGreaterThanOrEqualTo(Number.MIN_SAFE_INTEGER),
  Schema.isLessThanOrEqualTo(Number.MAX_SAFE_INTEGER),
);

const Timestamp = Schema.Int.check(
  Schema.isGreaterThanOrEqualTo(-8_640_000_000_000_000),
  Schema.isLessThanOrEqualTo(8_640_000_000_000_000),
);

const RunSummaryFields = {
  startedAtMs: Timestamp,
  activeSeconds: Schema.NullOr(Nonnegative),
  distanceMetres: Schema.NullOr(Nonnegative),
  secondsPerKilometre: Schema.NullOr(Positive),
};

const RoutePoint = Schema.Struct({
  latitude: Schema.Number.check(Schema.isGreaterThanOrEqualTo(-90), Schema.isLessThanOrEqualTo(90)),
  longitude: Schema.Number.check(Schema.isGreaterThanOrEqualTo(-180), Schema.isLessThanOrEqualTo(180)),
  segment: Schema.optionalKey(SafeInteger.check(Schema.isGreaterThanOrEqualTo(0))),
});

const RunSplit = Schema.Struct({
  distanceMetres: Nonnegative,
  activeSeconds: Nonnegative,
  averageBPM: Schema.NullOr(Positive),
});

export const RunDetail = Schema.Struct({
  ...RunSummaryFields,
  endedAtMs: Timestamp,
  calculationVersion: Schema.Literal(1),
  route: Schema.Array(RoutePoint).check(Schema.isMaxLength(1_000)),
  splits: Schema.Array(RunSplit).check(Schema.isMaxLength(200)),
  averageBPM: Schema.NullOr(Positive),
  maximumBPM: Schema.NullOr(Positive),
});

export type RunDetail = typeof RunDetail.Type;

export const RunDeclaration = Schema.Struct({
  recordingFormat: Schema.Literals([1, 2]),
  recordingBytes: SafeInteger.check(Schema.isGreaterThan(0)),
  recordingSha256: SHA256,
  detail: RunDetail,
}).check(Schema.makeFilter((declaration) => declaration.detail.endedAtMs >= declaration.detail.startedAtMs));

export type RunDeclaration = typeof RunDeclaration.Type;

export const SavedRun = Schema.Struct({ runId: RunID, detail: RunDetail });

export type SavedRun = typeof SavedRun.Type;

export const RunSummary = Schema.Struct({ runId: RunID, ...RunSummaryFields });

export type RunSummary = typeof RunSummary.Type;

export const HistoryCursor = Schema.Struct({ runId: RunID, startedAtMs: Timestamp });

export type HistoryCursor = typeof HistoryCursor.Type;

export const RunHistory = Schema.Struct({
  items: Schema.Array(RunSummary),
  nextCursor: Schema.NullOr(Schema.String),
});

export const SavedReceipt = Schema.Struct({
  status: Schema.Literal("saved"),
  runId: RunID,
  recordingSha256: SHA256,
  savedAt: SafeInteger,
});

export type SavedReceipt = typeof SavedReceipt.Type;

export const UploadRequired = Schema.Struct({ status: Schema.Literal("upload_required") });

export type UploadRequired = typeof UploadRequired.Type;

export class InvalidRunRequest extends Schema.TaggedError<InvalidRunRequest>()("InvalidRunRequest", {}) {}

export class InvalidRecording extends Schema.TaggedError<InvalidRecording>()("InvalidRecording", {}) {}

export class RunSizeLimit extends Schema.TaggedError<RunSizeLimit>()("RunSizeLimit", {}) {}

export class RunNotFound extends Schema.TaggedError<RunNotFound>()("RunNotFound", {}) {}

export class RunDeleted extends Schema.TaggedError<RunDeleted>()("RunDeleted", {}) {}

export class RunConflict extends Schema.TaggedError<RunConflict>()("RunConflict", {}) {}

export class RecordingAlreadyExists extends Schema.TaggedError<RecordingAlreadyExists>()("RecordingAlreadyExists", {}) {}

export class RunsUnavailable extends Schema.TaggedError<RunsUnavailable>()("RunsUnavailable", {}) {}

/** Opaque history cursors: base64url-encoded JSON of the last item's sort key. */

const decodeCursor = Schema.decodeUnknownEffect(Schema.fromJsonString(HistoryCursor));

export function parseCursor(cursor: string) {
  return Effect.try({
    try: () => decodeText(decodeBase64Url(cursor)),
    catch: () => new InvalidRunRequest(),
  }).pipe(
    Effect.flatMap(decodeCursor),
    Effect.mapError(() => new InvalidRunRequest()),
  );
}

export function encodeCursor(summary: RunSummary) {
  return encodeBase64Url(encodeText(JSON.stringify({ runId: summary.runId, startedAtMs: summary.startedAtMs })));
}

/**
 * Identifies a declaration so a retry with identical content is accepted
 * and a different declaration for the same run ID is a conflict.
 */
export function fingerprint(declaration: RunDeclaration) {
  const detail = declaration.detail;

  // The tuple fixes field order independently of JSON property order.
  const values = [
    declaration.recordingFormat, declaration.recordingBytes, declaration.recordingSha256,
    detail.startedAtMs, detail.endedAtMs, detail.activeSeconds, detail.distanceMetres, detail.secondsPerKilometre,
    detail.calculationVersion, detail.averageBPM, detail.maximumBPM,
    detail.route.map((point) => [point.latitude, point.longitude, point.segment ?? 0]),
    detail.splits.map((split) => [split.distanceMetres, split.activeSeconds, split.averageBPM]),
  ];

  return Effect.tryPromise({
    try: () => sha256(JSON.stringify(values)),
    catch: () => new RunsUnavailable(),
  });
}
