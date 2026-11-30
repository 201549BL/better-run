import { env } from "cloudflare:workers";

import { createHttpHandler } from "./app/HttpApp.ts";
import { runScheduledJobs } from "./app/Jobs.ts";

export default {
  fetch: createHttpHandler(() => env),
  scheduled() {
    return runScheduledJobs(env);
  },
} satisfies ExportedHandler<Env>;
