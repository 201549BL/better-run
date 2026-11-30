import { Schema } from "effect";
import { HttpApi, HttpApiEndpoint, HttpApiGroup } from "effect/http-api";

import { AccountsApi } from "./accounts/AccountsApi.ts";
import { CoachingApi } from "./coaching/CoachingApi.ts";
import { RunsApi } from "./runs/RunsApi.ts";

/** The whole public HTTP contract. Each feature declares its group in `XApi.ts`. */

export const Health = Schema.Struct({
  status: Schema.Literal("ok"),
});

export const BetterRunApi = HttpApi.make("BetterRun").add(
  HttpApiGroup.make("health").add(
    HttpApiEndpoint.get("check", "/health", { success: Health }),
  ),
  AccountsApi,
  RunsApi,
  CoachingApi,
);
