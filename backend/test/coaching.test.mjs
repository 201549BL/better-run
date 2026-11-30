import assert from "node:assert/strict";
import test from "node:test";

import { Effect, Layer } from "effect";

import { CoachModel } from "../src/coaching/CoachModel.ts";
import { GuidanceBudget } from "../src/coaching/GuidanceBudget.ts";
import { Coaching, CoachingLive } from "../src/coaching/Coaching.ts";
import { Runs } from "../src/runs/Runs.ts";

// Unit tests for the coaching service. Every dependency is a fake, so no D1, R2 or AI Gateway is involved.

const session = { accountID: "account", sessionID: "session" };

const detail = {
  activeSeconds: 1_800,
  distanceMetres: 5_000,
  secondsPerKilometre: 360,
  averageBPM: 150,
  maximumBPM: 172,
  splits: [],
};

function coach(context, { reserved = true, answer = { feedback: "Steady.", nextRunSuggestion: "Add strides." } } = {}) {
  const prompts = [];

  const ports = Layer.mergeAll(
    Layer.succeed(Runs, { getSavedRun: () => Effect.succeed({ detail }) }),
    Layer.succeed(GuidanceBudget, { reserve: () => Effect.succeed(reserved) }),
    Layer.succeed(CoachModel, {
      generate: (_instructions, input) => {
        prompts.push(JSON.parse(input));

        return Effect.succeed(answer);
      },
    }),
  );

  const run = Effect.gen(function* () {
    const coaching = yield* Coaching;

    return yield* coaching.coachRun(session, "run", context);
  });

  return { prompts, result: run.pipe(Effect.provide(CoachingLive.pipe(Layer.provide(ports)))) };
}

test("coaching returns the model's review and only offers questions the runner has not answered", async () => {
  const { prompts, result } = coach({ goal: "easy" });

  assert.deepEqual(await Effect.runPromise(result), { feedback: "Steady.", nextRunSuggestion: "Add strides." });
  assert.deepEqual(prompts[0].allowedQuestions, ["effort"]);
});

test("coaching stops before calling the model when the hourly budget is spent", async () => {
  const { prompts, result } = coach({}, { reserved: false });

  const error = await Effect.runPromise(Effect.flip(result));

  assert.equal(error._tag, "GuidanceLimitReached");
  assert.equal(prompts.length, 0);
});

test("coaching rejects a model that asks a question the runner already answered", async () => {
  const { result } = coach({ goal: "easy" }, { answer: { question: "goal" } });

  const error = await Effect.runPromise(Effect.flip(result));

  assert.equal(error._tag, "GuidanceUnavailable");
});
