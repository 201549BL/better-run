import { Context, Effect, Layer } from "effect";

import { toHex } from "../shared/Encoding.ts";
import { logFailure, loggedAs } from "../shared/Failure.ts";
import {
  InvalidRecording,
  maximumRecordingBytes,
  RecordingAlreadyExists,
  recordingUploadTimeoutSeconds,
  RunsUnavailable,
  RunSizeLimit,
} from "./Run.ts";
import type { RunID } from "./Run.ts";

/** Where a run's recording bytes live, and what they must hash to. */
export interface RecordingTarget {
  readonly objectKey: string;
  readonly sha256: string;
  readonly byteCount: number;
}

export interface DownloadedRecording {
  readonly body: ReadableStream<Uint8Array>;
  readonly byteCount: number;
  readonly sha256: string;
}

const accountRecordingsPrefix = (accountID: string) => `recordings/${accountID}/`;

export const recordingObjectKey = (accountID: string, runId: RunID) => `${accountRecordingsPrefix(accountID)}${runId}`;

/** Recording bytes. Every read and write verifies size and SHA-256 against the target. */
export class Recordings extends Context.Service<Recordings, {
  readonly exists: (recording: RecordingTarget) => Effect.Effect<boolean, RunsUnavailable>;
  readonly put: (
    recording: RecordingTarget,
    body: ReadableStream<Uint8Array>,
    signal: AbortSignal,
  ) => Effect.Effect<void, InvalidRecording | RecordingAlreadyExists | RunSizeLimit | RunsUnavailable>;
  readonly download: (recording: RecordingTarget) => Effect.Effect<DownloadedRecording, RunsUnavailable>;
  readonly remove: (accountID: string, runId: RunID) => Effect.Effect<void, RunsUnavailable>;
  /** Deletes up to one page of an account's recordings. Resolves `true` while more may remain. */
  readonly sweepAccount: (accountID: string) => Effect.Effect<boolean, RunsUnavailable>;
}>()("better-run/Recordings") {}

const unavailable = loggedAs("recordings_r2", () => new RunsUnavailable());

function verifies(object: R2Object, recording: RecordingTarget) {
  const digest = object.checksums.sha256;

  const matches = object.size === recording.byteCount
    && digest !== undefined
    && toHex(new Uint8Array(digest)) === recording.sha256;

  if (!matches) logFailure("recordings_r2_integrity", new Error(`Stored object ${object.key} does not match its run`));

  return matches;
}

export function RecordingsR2(bucket: () => R2Bucket) {
  return Layer.succeed(Recordings, {
    exists: (recording) => Effect.gen(function* () {
      const object = yield* Effect.tryPromise({
        try: () => bucket().head(recording.objectKey),
        catch: unavailable,
      });

      if (object === null) return false;

      if (!verifies(object, recording)) return yield* new RunsUnavailable();

      return true;
    }),
    put: (recording, body, requestSignal) => Effect.tryPromise({
      try: async () => {
        const fixed = new FixedLengthStream(recording.byteCount);
        const abort = new AbortController();
        const signal = AbortSignal.any([requestSignal, AbortSignal.timeout(recordingUploadTimeoutSeconds * 1000), abort.signal]);
        let length = 0;
        let bodyFailure: InvalidRecording | RunSizeLimit | undefined;

        const bounded = new TransformStream<Uint8Array, Uint8Array>({
          transform(chunk, controller) {
            length += chunk.byteLength;

            if (length > maximumRecordingBytes) bodyFailure = new RunSizeLimit();
            else if (length > recording.byteCount) bodyFailure = new InvalidRecording();

            if (bodyFailure) throw bodyFailure;

            controller.enqueue(chunk);
          },
          flush() {
            if (length !== recording.byteCount) {
              bodyFailure = new InvalidRecording();
              throw bodyFailure;
            }
          },
        });

        const transfer = body.pipeThrough(bounded).pipeTo(fixed.writable, { signal });

        const store = Promise.resolve().then(() => bucket().put(recording.objectKey, fixed.readable, {
          onlyIf: new Headers({ "If-None-Match": "*" }),
          sha256: recording.sha256,
          httpMetadata: { contentType: "application/octet-stream" },
        })).then((object) => {
          if (!object) throw new RecordingAlreadyExists();

          return object;
        });

        try {
          const [, object] = await Promise.all([transfer, store]);

          if (!verifies(object, recording)) throw new RunsUnavailable();
        } catch (error) {
          abort.abort(error);
          await Promise.allSettled([transfer, store]);

          if (bodyFailure) throw bodyFailure;

          throw error;
        }
      },
      catch: (error) => {
        if (error instanceof RecordingAlreadyExists || error instanceof InvalidRecording || error instanceof RunSizeLimit) {
          return error;
        }

        // R2 reports checksum mismatches as error 10037 in its Worker binding.
        if (error instanceof Error && error.message.includes("(10037)")) return new InvalidRecording();

        return unavailable(error);
      },
    }),
    download: (recording) => Effect.gen(function* () {
      const object = yield* Effect.tryPromise({
        try: () => bucket().get(recording.objectKey),
        catch: unavailable,
      });

      if (!object) return yield* new RunsUnavailable();

      if (!verifies(object, recording)) {
        yield* Effect.promise(() => object.body.cancel().catch(() => undefined));

        return yield* new RunsUnavailable();
      }

      return {
        body: object.body.pipeThrough(new FixedLengthStream(object.size)),
        byteCount: object.size,
        sha256: recording.sha256,
      };
    }),
    remove: (accountID, runId) => Effect.tryPromise({
      try: () => bucket().delete(recordingObjectKey(accountID, runId)),
      catch: unavailable,
    }),
    sweepAccount: (accountID) => Effect.tryPromise({
      try: async () => {
        const page = await bucket().list({ prefix: accountRecordingsPrefix(accountID), limit: 100 });

        if (page.objects.length === 0) return page.truncated;

        await bucket().delete(page.objects.map((object) => object.key));

        return true;
      },
      catch: unavailable,
    }),
  });
}
