import { Context, Effect, Layer, Schema } from "effect";

import { loggedAs } from "../shared/Failure.ts";
import { GuidanceAnswer, GuidanceUnavailable } from "./Guidance.ts";

export class CoachModel extends Context.Service<CoachModel, {
  /** Returns a decoded answer, or `GuidanceUnavailable` on timeout, refusal or malformed output. */
  readonly generate: (instructions: string, input: string) => Effect.Effect<GuidanceAnswer, GuidanceUnavailable>;
}>()("better-run/CoachModel") {}

const GatewayResponse = Schema.Struct({
  status: Schema.Literal("completed"),
  output: Schema.Array(Schema.Struct({
    type: Schema.String,
    content: Schema.optionalKey(Schema.Array(Schema.Struct({
      type: Schema.String,
      text: Schema.optionalKey(Schema.String),
    }))),
  })),
});

const decodeAnswer = Schema.decodeUnknownEffect(Schema.fromJsonString(GuidanceAnswer), {
  onExcessProperty: "error",
});

const decodeCompletion = Schema.decodeUnknownEffect(GatewayResponse);

const unavailable = loggedAs("coach_model", () => new GuidanceUnavailable());

/** Workers AI through AI Gateway. */
export function CoachModelAiGateway(ai: () => Ai, gatewayID: () => string) {
  return Layer.succeed(CoachModel, {
    generate(instructions, input) {
      return Effect.gen(function* () {
        const gateway = gatewayID();

        if (!gateway) return yield* Effect.fail(unavailable(new Error("AI_GATEWAY_ID is not set")));

        const result = yield* Effect.tryPromise({
          try: () => ai().run("openai/gpt-6-luna", {
            instructions,
            // JSON mode requires the input message itself to mention JSON.
            input: `Return your answer as a JSON object.\n\n${input}`,
            max_output_tokens: 400,
            reasoning: { effort: "low" },
            store: false,
            text: { format: { type: "json_object" } },
          }, { gateway: { id: gateway, skipCache: true, collectLog: false } }),
          catch: unavailable,
        });

        const completion = yield* decodeCompletion(result).pipe(Effect.mapError(unavailable));

        const message = completion.output.find((item) => item.type === "message");
        const answer = message?.content?.find((item) => item.type === "output_text")?.text;

        if (!answer) return yield* Effect.fail(unavailable(new Error("Model returned no output text")));

        return yield* decodeAnswer(answer).pipe(Effect.mapError(unavailable));
      }).pipe(Effect.timeoutOrElse({
        duration: "20 seconds",
        orElse: () => Effect.fail(unavailable(new Error("Timed out after 20 seconds"))),
      }));
    },
  });
}
