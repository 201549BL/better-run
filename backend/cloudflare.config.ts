import { bindings, defineConfig, triggers } from "cf/config";

import * as entrypoint from "./src/main.ts" with { type: "cf-worker" };

export default defineConfig(({ mode }) => ({
  worker: {
    name: "better-run-backend",
    compatibilityDate: "2026-11-25",
    entrypoint,
    env: {
      DB: mode === "development"
        ? bindings.d1({ name: "better-run-backend", id: "09afa890-a620-434d-90af-c56e52e43a91" })
        : bindings.d1({ name: "better-run-backend", id: "91a003c1-5580-4423-b53c-7293627fc2cc" }),
      RECORDINGS: bindings.r2({ name: "better-run-backend-recordings" }),
      AUTH_RATE_LIMIT: bindings.rateLimit({ namespace: "837102", simple: { limit: 60, period: 60 } }),
      AI: bindings.ai(),
      AI_GATEWAY_ID: bindings.secret(),
      APPLE_CLIENT_ID: bindings.json("no.eirikbjorndal.BetterRun"),
      APPLE_TEAM_ID: bindings.secret(),
      APPLE_KEY_ID: bindings.secret(),
      APPLE_PRIVATE_KEY: bindings.secret(),
      APPLE_TOKEN_ENCRYPTION_KEY: bindings.secret(),
    },
    triggers: [triggers.scheduled({ schedule: "*/5 * * * *" })],
    observability: {
      enabled: true,
      redactQueryString: true,
      logs: { enabled: true, invocationLogs: false },
      traces: { enabled: false },
    },
  },
}));
