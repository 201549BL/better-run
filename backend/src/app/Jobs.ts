import { Effect, Layer } from "effect";

import { processAccountDeletions } from "../accounts/AccountDeletion.ts";
import { serviceLayers } from "./Layers.ts";

/** Composition root for the cron trigger. */
export function runScheduledJobs(bindings: Env): Promise<void> {
  const { deletionJobs, apple, runs, coaching } = serviceLayers(() => bindings);
  const live = Layer.mergeAll(deletionJobs, apple, runs, coaching);

  return Effect.runPromise(processAccountDeletions.pipe(Effect.provide(live)));
}
