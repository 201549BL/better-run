import { Schema } from "effect";
import { HttpApiEndpoint, HttpApiGroup, HttpApiSchema } from "effect/http-api";

import { RequireSession } from "../shared/Session.ts";
import {
  InvalidRecording,
  InvalidRunRequest,
  RecordingAlreadyExists,
  RunConflict,
  RunDeclaration,
  RunDeleted,
  RunHistory,
  RunID,
  RunNotFound,
  RunsUnavailable,
  RunSizeLimit,
  SavedReceipt,
  SavedRun,
  UploadRequired,
} from "./Run.ts";

const RunNotFoundResponse = RunNotFound.pipe(HttpApiSchema.status(404));
const RunDeletedResponse = RunDeleted.pipe(HttpApiSchema.status(410));
const RunsUnavailableResponse = RunsUnavailable.pipe(HttpApiSchema.status(503));

const BadRequest = InvalidRunRequest.pipe(HttpApiSchema.status(400));
const SizeLimit = RunSizeLimit.pipe(HttpApiSchema.status(413));
const Params = { runId: RunID };

export const RunsApi = HttpApiGroup.make("runs").add(
  HttpApiEndpoint.put("declareSave", "/v1/runs/:runId", {
    params: Params,
    payload: RunDeclaration,
    success: [SavedReceipt, UploadRequired.pipe(HttpApiSchema.status(202))],
    error: [BadRequest, SizeLimit, RunConflict.pipe(HttpApiSchema.status(409)), RunDeletedResponse, RunsUnavailableResponse],
  }),
  HttpApiEndpoint.put("uploadRecording", "/v1/runs/:runId/recording", {
    params: Params,
    headers: { "if-none-match": Schema.Literal("*") },
    payload: HttpApiSchema.StreamUint8Array({ contentType: "application/octet-stream" }),
    success: SavedReceipt.pipe(HttpApiSchema.status(201)),
    error: [
      BadRequest,
      RunNotFoundResponse,
      RunDeletedResponse,
      SizeLimit,
      RecordingAlreadyExists.pipe(HttpApiSchema.status(412)),
      InvalidRecording.pipe(HttpApiSchema.status(422)),
      RunsUnavailableResponse,
    ],
  }),
  HttpApiEndpoint.get("listRuns", "/v1/runs", {
    query: { cursor: Schema.optionalKey(Schema.String.check(Schema.isMaxLength(128))) },
    success: RunHistory,
    error: [BadRequest, RunsUnavailableResponse],
  }),
  HttpApiEndpoint.get("getRun", "/v1/runs/:runId", {
    params: Params,
    success: SavedRun,
    error: [RunNotFoundResponse, RunsUnavailableResponse],
  }),
  HttpApiEndpoint.delete("deleteRun", "/v1/runs/:runId", {
    params: Params,
    success: HttpApiSchema.Empty(202),
    error: [RunNotFoundResponse, RunsUnavailableResponse],
  }),
  HttpApiEndpoint.get("exportRecording", "/v1/runs/:runId/recording", {
    params: Params,
    success: HttpApiSchema.StreamUint8Array({ contentType: "application/octet-stream" }),
    error: [RunNotFoundResponse, RunsUnavailableResponse],
  }),
).middleware(RequireSession);
