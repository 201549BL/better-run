import { Layer } from "effect";

import { DeletionJobStoreD1 } from "../accounts/AccountDeletion.ts";
import { AccountsD1 } from "../accounts/Accounts.ts";
import { AppleLive } from "../accounts/Apple.ts";
import { CoachingLive } from "../coaching/Coaching.ts";
import { CoachModelAiGateway } from "../coaching/CoachModel.ts";
import { GuidanceBudgetD1 } from "../coaching/GuidanceBudget.ts";
import { RecordingsR2 } from "../runs/Recordings.ts";
import { RunsD1 } from "../runs/Runs.ts";

/** Every service, built on its Cloudflare binding. HTTP and the cron trigger pick what they need. */
export function serviceLayers(bindings: () => Env) {
  const database = () => bindings().DB;

  const apple = AppleLive(() => ({
    clientID: bindings().APPLE_CLIENT_ID,
    teamID: bindings().APPLE_TEAM_ID,
    keyID: bindings().APPLE_KEY_ID,
    privateKey: bindings().APPLE_PRIVATE_KEY,
    tokenEncryptionKey: bindings().APPLE_TOKEN_ENCRYPTION_KEY,
  }));

  const runs = RunsD1(database).pipe(Layer.provide(RecordingsR2(() => bindings().RECORDINGS)));

  const accounts = AccountsD1(database).pipe(Layer.provide(apple));

  const coaching = CoachingLive.pipe(Layer.provide(Layer.mergeAll(
    runs,
    GuidanceBudgetD1(database),
    CoachModelAiGateway(() => bindings().AI, () => bindings().AI_GATEWAY_ID),
  )));

  const deletionJobs = DeletionJobStoreD1(database);

  return { apple, runs, accounts, coaching, deletionJobs };
}
