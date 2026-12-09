import { Effect, Schema } from "effect";
import { HttpServerRequest, HttpServerResponse } from "effect/http";
import { HttpApiBuilder } from "effect/http-api";

import { BetterRunApi } from "../Api.ts";
import { decodeText } from "../shared/Encoding.ts";
import { CurrentSession } from "../shared/Session.ts";
import { InvalidRunRequest, RunDeclaration, RunSizeLimit } from "./Run.ts";
import { Runs } from "./Runs.ts";
import type { RecordingUpload } from "./Runs.ts";

const maximumDeclarationBytes = 192 * 1024;

const decodeDeclaration = Schema.decodeUnknownEffect(Schema.fromJsonString(RunDeclaration), {
  onExcessProperty: "error",
});

function webRequest(request: HttpServerRequest.HttpServerRequest) {
  return HttpServerRequest.toWeb(request).pipe(Effect.mapError(() => new InvalidRunRequest()));
}

/** The request body, if it has exactly this media type and no content encoding. */
function bodyOfType(request: Request, mediaType: string) {
  const type = request.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();

  return type === mediaType && !request.headers.has("content-encoding") ? request.body : null;
}

function readDeclaration(request: Request) {
  const body = bodyOfType(request, "application/json");

  if (!body) return Effect.fail(new InvalidRunRequest());

  const declaredLength = request.headers.get("content-length");

  if (declaredLength !== null && Number(declaredLength) > maximumDeclarationBytes) {
    return Effect.fail(new RunSizeLimit());
  }

  return Effect.tryPromise({
    try: async () => {
      const reader = body.getReader();
      const bytes = new Uint8Array(maximumDeclarationBytes);
      let length = 0;

      try {
        for (;;) {
          const chunk = await reader.read();

          if (chunk.done) break;

          if (length + chunk.value.byteLength > maximumDeclarationBytes) throw new RunSizeLimit();

          bytes.set(chunk.value, length);
          length += chunk.value.byteLength;
        }
      } catch (error) {
        await reader.cancel().catch(() => undefined);
        throw error;
      } finally {
        reader.releaseLock();
      }

      return decodeText(bytes.subarray(0, length));
    },
    catch: (error) => error instanceof RunSizeLimit ? error : new InvalidRunRequest(),
  }).pipe(
    Effect.flatMap((body) => decodeDeclaration(body).pipe(Effect.mapError(() => new InvalidRunRequest()))),
  );
}

function readUpload(request: Request): Effect.Effect<RecordingUpload, InvalidRunRequest> {
  return Effect.gen(function* () {
    const body = bodyOfType(request, "application/octet-stream");
    const declaredLength = request.headers.get("content-length");

    if (!body) return yield* new InvalidRunRequest();

    if (declaredLength !== null && !/^\d+$/.test(declaredLength)) return yield* new InvalidRunRequest();

    return { body, declaredLength: declaredLength === null ? null : Number(declaredLength), signal: request.signal };
  });
}

/** Reads request bodies and calls `Runs`. */
export const RunsHttp = HttpApiBuilder.group(BetterRunApi, "runs", Effect.fn(function* (handlers) {
  const runs = yield* Runs;

  return handlers
    .handleRaw("declareSave", ({ params, request }) => Effect.gen(function* () {
      const session = yield* CurrentSession;
      const web = yield* webRequest(request);
      const declaration = yield* readDeclaration(web);

      return yield* runs.declareSave(session, params.runId, declaration);
    }))
    .handleRaw("uploadRecording", ({ params, request }) => Effect.gen(function* () {
      const session = yield* CurrentSession;
      const web = yield* webRequest(request);

      return yield* runs.uploadRecording(session, params.runId, readUpload(web));
    }))
    .handle("listRuns", ({ query }) => Effect.gen(function* () {
      const session = yield* CurrentSession;

      return yield* runs.listRuns(session, query.cursor);
    }))
    .handle("getRun", ({ params }) => Effect.gen(function* () {
      const session = yield* CurrentSession;

      return yield* runs.getSavedRun(session, params.runId);
    }))
    .handle("deleteRun", ({ params }) => Effect.gen(function* () {
      const session = yield* CurrentSession;

      yield* runs.deleteRun(session, params.runId);
    }))
    .handleRaw("exportRecording", ({ params }) => Effect.gen(function* () {
      const session = yield* CurrentSession;
      const recording = yield* runs.exportRecording(session, params.runId);

      const response = new Response(recording.body, {
        headers: {
          "Content-Disposition": `attachment; filename="run-${params.runId}.json"`,
          "Content-Encoding": "identity",
          "Content-Length": String(recording.byteCount),
          "Content-Type": "application/octet-stream",
          "X-Recording-SHA256": recording.sha256,
        },
      });

      return HttpServerResponse.fromWeb(response);
    }));
}));
