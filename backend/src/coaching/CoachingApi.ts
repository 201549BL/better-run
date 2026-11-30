import { HttpApiEndpoint, HttpApiGroup, HttpApiSchema } from "effect/http-api";

import { RunID, RunNotFound, RunsUnavailable } from "../runs/Run.ts";
import { RequireSession } from "../shared/Session.ts";
import { GuidanceContext, GuidanceLimitReached, GuidanceQuestion, GuidanceReview, GuidanceUnavailable } from "./Guidance.ts";

export const CoachingApi = HttpApiGroup.make("coaching").add(
  HttpApiEndpoint.post("coach", "/v1/runs/:runId/guidance", {
    params: { runId: RunID },
    payload: GuidanceContext,
    success: [GuidanceReview, GuidanceQuestion],
    error: [
      GuidanceUnavailable.pipe(HttpApiSchema.status(503)),
      GuidanceLimitReached.pipe(HttpApiSchema.status(429)),
      RunNotFound.pipe(HttpApiSchema.status(404)),
      RunsUnavailable.pipe(HttpApiSchema.status(503)),
    ],
  }),
).middleware(RequireSession);
