import { Context, Effect, Layer } from "effect";

import type { RunID, RunNotFound, RunsUnavailable } from "../runs/Run.ts";
import { Runs } from "../runs/Runs.ts";
import type { Session, SessionExpired } from "../shared/Session.ts";
import { CoachModel } from "./CoachModel.ts";
import { GuidanceLimitReached, GuidanceUnavailable } from "./Guidance.ts";
import type { GuidanceAnswer, GuidanceContext } from "./Guidance.ts";
import { GuidanceBudget } from "./GuidanceBudget.ts";

const instructions = [
  "You are Better Run's running coach. The runner has already seen the stats.",
  "If knowing the goal or perceived effort would materially change your advice and that answer is missing, ask one question.",
  'Your JSON output must be either {"question":"goal"} or {"question":"effort"} for an allowed question,',
  'or {"feedback":"a brief observation about this run","nextRunSuggestion":"one specific action for next time"}.',
  "A skipped answer counts as answered. Never repeat an answered question.",
  "Use available evidence. Pace or heart rate alone does not support conclusions about effort, health, or heart-rate zones.",
  "Focus on one practical observation and use short conversational sentences.",
].join(" ");

type CoachingFailure = GuidanceLimitReached | GuidanceUnavailable | RunNotFound | SessionExpired | RunsUnavailable;

export class Coaching extends Context.Service<Coaching, {
  readonly coachRun: (
    session: Session,
    runId: RunID,
    context: GuidanceContext,
  ) => Effect.Effect<GuidanceAnswer, CoachingFailure>;
  /** Account deletion: drops the account's request budget. */
  readonly eraseAccount: (accountID: string) => Effect.Effect<void, GuidanceUnavailable>;
}>()("better-run/Coaching") {}

export const CoachingLive = Layer.effect(Coaching, Effect.gen(function* () {
  const runs = yield* Runs;
  const budget = yield* GuidanceBudget;
  const model = yield* CoachModel;

  return {
    coachRun: Effect.fn("coachRun")(function* (session: Session, runId: RunID, context: GuidanceContext) {
      const { detail } = yield* runs.getSavedRun(session, runId);
      const reserved = yield* budget.reserve(session);

      if (!reserved) return yield* new GuidanceLimitReached();

      const canAskGoal = context.goal === undefined;
      const canAskEffort = context.effort === undefined && context.perceivedEffort === undefined;

      const answer = yield* model.generate(instructions, JSON.stringify({
        activeSeconds: detail.activeSeconds,
        distanceMetres: detail.distanceMetres,
        secondsPerKilometre: detail.secondsPerKilometre,
        averageBPM: detail.averageBPM,
        maximumBPM: detail.maximumBPM,
        totalSplits: detail.splits.length,
        splits: detail.splits.slice(0, 24),
        context,
        allowedQuestions: [...(canAskGoal ? ["goal"] : []), ...(canAskEffort ? ["effort"] : [])],
      }));

      if ("question" in answer && (
        (answer.question === "goal" && !canAskGoal) || (answer.question === "effort" && !canAskEffort)
      )) return yield* new GuidanceUnavailable();

      return answer;
    }),
    eraseAccount: budget.eraseAccount,
  };
}));
