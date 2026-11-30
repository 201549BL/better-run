import { Effect } from "effect";
import { HttpApiBuilder } from "effect/http-api";

import { BetterRunApi } from "../Api.ts";
import { CurrentSession } from "../shared/Session.ts";
import { Coaching } from "./Coaching.ts";

export const CoachingHttp = HttpApiBuilder.group(BetterRunApi, "coaching", Effect.fn(function* (handlers) {
  const coaching = yield* Coaching;

  return handlers.handle("coach", ({ params, payload }) => Effect.gen(function* () {
    const session = yield* CurrentSession;

    return yield* coaching.coachRun(session, params.runId, payload);
  }));
}));
