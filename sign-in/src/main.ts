import { env } from "cloudflare:workers";
import { ByteSize, Effect, Layer } from "effect";
import { HttpRouter, HttpServer, HttpServerRequest } from "effect/http";
import { HttpApiBuilder } from "effect/http-api";

import { SignInApi } from "./Api.ts";
import { ClientAssertionsLive } from "./ClientAssertions.ts";
import { AssertionsRateLimit, OAuthHttp } from "./Http.ts";

const live = HttpApiBuilder.layer(SignInApi).pipe(
  Layer.provide(OAuthHttp(() => env.APPLE_APP_ID)),
  Layer.provide(ClientAssertionsLive(() => ({ origin: env.CLIENT_ORIGIN, privateKey: env.CLIENT_PRIVATE_KEY }))),
  Layer.provide(AssertionsRateLimit(() => env.RATE_LIMIT)),
  Layer.provide(HttpServer.layerServices),
);

const { handler } = HttpRouter.toWebHandler(live, {
  disableLogger: true,
  middleware: (request) => Effect.provideService(request, HttpServerRequest.MaxBodySize, ByteSize.kibibytes(16)),
});

export default {
  async fetch(request) {
    const response = await handler(request);
    const privateResponse = new Response(response.body, response);
    privateResponse.headers.set("Cache-Control", "private, no-store");

    return privateResponse;
  },
} satisfies ExportedHandler<Env>;
