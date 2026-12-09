import { Effect, Layer } from "effect";

import { processAccountDeletions } from "../accounts/AccountDeletion.ts";
import { Runs } from "../runs/Runs.ts";
import { serviceLayers } from "./Layers.ts";

/** Composition root for the cron trigger. */
export function runScheduledJobs(bindings: Env): Promise<void> {
  const { deletionJobs, apple, runs, coaching } = serviceLayers(() => bindings);
  const live = Layer.mergeAll(deletionJobs, apple, runs, coaching);

  const jobs = processAccountDeletions.pipe(Effect.andThen(
    Effect.flatMap(Runs, (runs) => runs.sweepDeletedRecordings()),
  ));

  return Effect.runPromise(jobs.pipe(Effect.provide(live)));
}
