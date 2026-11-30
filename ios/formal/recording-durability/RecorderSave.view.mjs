export const title = "Saving accepted recording evidence";

export function state(v) {
  if (v.runState === "saved" || v.runState === "reviewing") {
    const missing = v.accepted.some(id => !v.durable.includes(id));
    if (v.durableState !== v.runState || missing) return "Result visible before evidence committed";
    return v.runState === "saved" ? "Saved durably" : "Run ready for review";
  }
  if (v.runState === "discarded") return "Run discarded";
  if (v.runState === "recording") return v.accepted.length ? "Recording with accepted evidence" : "Recording";
  if (v.finish === "idle") return "Save failed; retry available";
  if (!v.fenced) return "Saving; callbacks still accepted";
  if (v.finish === "install") return "Capture stopped; delivery wait pending";
  if (v.finish === "save") return v.drainResult === "ok" ? "Drain complete; save commit pending" : "Save commit pending without draining";
  if (v.drainResult === "ok") return "Delivery completed; finish awaits result";
  if (v.drainResult === "error") return "Delivery failed; finish awaits result";
  return "Draining accepted evidence";
}

export function step(action, from, to) {
  if (action === "InstallFinishDrain" && to.finish === "save") return "skip waiting for delivery";
  if (action === "Save" && to.runState === "saved" && to.durableState !== "saved") return "publish saved although storage failed";
  const names = {
    AcceptCallback: "accept recording evidence",
    BeginFinish: "finish or retry",
    StopFence: "capture stops accepting callbacks",
    InstallFinishDrain: "wait for queued delivery",
    WorkerCheckpoint: "commit evidence, or retain it if storage fails",
    CompleteWorker: "delivery worker completes",
    FinishDrainReturns: "delivery completes or reports failure",
    Save: "commit the result, or report storage failure",
    CompleteReview: to.runState === "discarded" ? "discard the run" : "save the run",
    ResumeReview: "resume the same run",
  };
  return names[action] ?? action;
}

export const group = v => v.runState;
export const colors = { recording: "blue", saving: "yellow", finishing: "yellow", reviewing: "blue", saved: "teal", discarded: "tan" };
