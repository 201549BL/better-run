import { Schema } from "effect";

export const GuidanceContext = Schema.Struct({
  goal: Schema.optionalKey(Schema.Literals(["easy", "steady", "workout", "race", "noGoal", "skipped"])),
  effort: Schema.optionalKey(Schema.Literals(["easy", "moderate", "hard", "allOut", "skipped"])),
  perceivedEffort: Schema.optionalKey(Schema.Int.check(Schema.isBetween({ minimum: 1, maximum: 10 }))),
});

export type GuidanceContext = typeof GuidanceContext.Type;

export const GuidanceReview = Schema.Struct({
  feedback: Schema.Trimmed.check(Schema.isMinLength(1), Schema.isMaxLength(900)),
  nextRunSuggestion: Schema.Trimmed.check(Schema.isMinLength(1), Schema.isMaxLength(450)),
});

export const GuidanceQuestion = Schema.Struct({ question: Schema.Literals(["goal", "effort"]) });

export const GuidanceAnswer = Schema.Union([GuidanceReview, GuidanceQuestion]);

export type GuidanceAnswer = typeof GuidanceAnswer.Type;

export class GuidanceUnavailable extends Schema.TaggedError<GuidanceUnavailable>()("GuidanceUnavailable", {}) {}

export class GuidanceLimitReached extends Schema.TaggedError<GuidanceLimitReached>()("GuidanceLimitReached", {}) {}
