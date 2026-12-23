import { bindings, defineConfig } from "cf/config";

import * as entrypoint from "./src/main.ts" with { type: "cf-worker" };

/** The origin and key are pinned to every session. Changing either signs every runner out. */
export default defineConfig({
  worker: {
    name: "better-run-sign-in",
    compatibilityDate: "2026-11-25",
    entrypoint,
    domains: ["better-run.app"],
    workersDev: false,
    previewUrls: false,
    env: {
      CLIENT_ORIGIN: bindings.json("https://better-run.app"),
      CLIENT_PRIVATE_KEY: bindings.secret(),
      APPLE_APP_ID: bindings.json("DNPD2D9266.no.eirikbjorndal.BetterRun"),
      RATE_LIMIT: bindings.rateLimit({ namespace: "837103", simple: { limit: 60, period: 60 } }),
    },
    observability: {
      enabled: true,
      redactQueryString: true,
      logs: { enabled: true, invocationLogs: false },
      traces: { enabled: false },
    },
  },
});
