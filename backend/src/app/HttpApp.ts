import { ByteSize, Effect, Layer } from "effect";
import { HttpRouter, HttpServer, HttpServerRequest } from "effect/http";
import { HttpApiBuilder } from "effect/http-api";

import { AccountsHttp, AccountsMiddleware } from "../accounts/AccountsHttp.ts";
import { BetterRunApi, Health } from "../Api.ts";
import { CoachingHttp } from "../coaching/CoachingHttp.ts";
import { RunsHttp } from "../runs/RunsHttp.ts";
import { serviceLayers } from "./Layers.ts";

const HealthHttp = HttpApiBuilder.group(BetterRunApi, "health", (handlers) =>
  handlers.handle("check", () => Effect.succeed(Health.make({ status: "ok" }))),
);

/** Composition root for HTTP: plugs each feature's service into its handlers. */
export function createHttpHandler(bindings: () => Env) {
  const { accounts, runs, coaching } = serviceLayers(bindings);

  const middleware = AccountsMiddleware(() => bindings().AUTH_RATE_LIMIT).pipe(Layer.provide(accounts));

  const handlers = Layer.mergeAll(
    HealthHttp,
    AccountsHttp.pipe(Layer.provide(accounts)),
    RunsHttp.pipe(Layer.provide(runs)),
    CoachingHttp.pipe(Layer.provide(coaching)),
  ).pipe(Layer.provide(middleware));

  const live = HttpApiBuilder.layer(BetterRunApi).pipe(
    Layer.provide(handlers),
    Layer.provide(HttpServer.layerServices),
  );

  const { handler } = HttpRouter.toWebHandler(live, {
    disableLogger: true,
    middleware: (request) => Effect.provideService(request, HttpServerRequest.MaxBodySize, ByteSize.kibibytes(16)),
  });

  return async (request: Request) => {
    const response = await handler(request);
    const privateResponse = new Response(response.body, response);
    privateResponse.headers.set("Cache-Control", "private, no-store");

    return privateResponse;
  };
}
