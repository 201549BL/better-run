--------------------------- MODULE RecorderSave ---------------------------
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS ObservationCount, Capacity, MaxCallbacks, MaxNormalDrains,
          MaxFaults, MaxAttempts, SkipDrain, PublishBeforeCommit

VARIABLES runState, durableState, accepted, callbacks, queue, pending, durable,
          tasks, worker, copied, normalDrains, finish, fenced, drainResult,
          faults, attempts

vars == <<runState, durableState, accepted, callbacks, queue, pending, durable,
          tasks, worker, copied, normalDrains, finish, fenced, drainResult,
          faults, attempts>>

IDs == 1..ObservationCount
Elements(s) == {s[i] : i \in 1..Len(s)}
Ordered(s) == SelectSeq([i \in 1..ObservationCount |-> i], LAMBDA i: i \in s)

Init == /\ runState = "recording"
        /\ durableState = "recording"
        /\ accepted = {}
        /\ callbacks = 0
        /\ queue = <<>>
        /\ pending = <<>>
        /\ durable = {}
        /\ tasks = <<>>
        /\ worker = "head"
        /\ copied = {}
        /\ normalDrains = 0
        /\ finish = "idle"
        /\ fenced = FALSE
        /\ drainResult = "none"
        /\ faults = 0
        /\ attempts = 0

AcceptCallback ==
    /\ ~fenced /\ callbacks < MaxCallbacks
    /\ \E batch \in SUBSET (IDs \ accepted):
           /\ batch # {} /\ Cardinality(batch) <= Capacity
           /\ queue' = Append(queue, batch)
           /\ accepted' = accepted \cup batch
    /\ callbacks' = callbacks + 1
    /\ UNCHANGED <<runState, durableState, pending, durable, tasks, worker,
                   copied, normalDrains, finish, fenced, drainResult, faults, attempts>>

InstallNormalDrain ==
    /\ normalDrains < MaxNormalDrains /\ normalDrains < callbacks
    /\ tasks' = Append(tasks, "normal")
    /\ normalDrains' = normalDrains + 1
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, worker, copied, finish, fenced, drainResult, faults, attempts>>

CommitPayload(state) ==
    /\ durable' = durable \cup Elements(pending)
    /\ pending' = <<>>
    /\ durableState' = state

BeginFinish ==
    /\ finish = "idle" /\ runState \in {"recording", "saving", "finishing"}
    /\ attempts < MaxAttempts
    /\ attempts' = attempts + 1
    /\ drainResult' = "none"
    /\ IF runState \in {"saving", "finishing"}
          THEN /\ finish' = "stop"
               /\ UNCHANGED <<runState, durableState, pending, durable, faults>>
          ELSE \/ \E closingState \in {"saving", "finishing"}:
                    /\ CommitPayload(closingState) /\ runState' = closingState
                    /\ finish' = "stop" /\ UNCHANGED faults
               \/ /\ faults < MaxFaults /\ faults' = faults + 1
                  /\ finish' = "idle"
                  /\ UNCHANGED <<runState, durableState, pending, durable>>
    /\ UNCHANGED <<accepted, callbacks, queue, tasks, worker, copied,
                   normalDrains, fenced>>

StopFence ==
    /\ finish = "stop"
    /\ fenced' = TRUE /\ finish' = "install"
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, tasks, worker, copied, normalDrains, drainResult, faults, attempts>>

InstallFinishDrain ==
    /\ finish = "install"
    /\ IF SkipDrain
          THEN /\ finish' = "save" /\ UNCHANGED tasks
          ELSE /\ tasks' = Append(tasks, "durable") /\ finish' = "waiting"
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, worker, copied, normalDrains, fenced, drainResult, faults, attempts>>

CopyHead ==
    /\ tasks # <<>> /\ worker = "head" /\ queue # <<>>
    /\ copied' = Head(queue) /\ worker' = "ingest"
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, tasks, normalDrains, finish, fenced, drainResult, faults, attempts>>

Ingest ==
    /\ worker \in {"ingest", "reingest"}
    /\ Len(pending) + Cardinality(copied) <= Capacity
    /\ pending' = pending \o Ordered(copied)
    /\ worker' = (IF Head(tasks) = "durable" THEN "checkpoint" ELSE "retire")
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, durable,
                   tasks, copied, normalDrains, finish, fenced, drainResult, faults, attempts>>

BacklogFull ==
    /\ worker = "ingest" /\ Len(pending) + Cardinality(copied) > Capacity
    /\ IF Head(tasks) = "durable"
          THEN /\ worker' = "recover" /\ UNCHANGED <<tasks, copied>>
          ELSE /\ worker' = "head" /\ tasks' = Tail(tasks) /\ copied' = {}
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, normalDrains, finish, fenced, drainResult, faults, attempts>>

WorkerCheckpoint ==
    /\ worker \in {"recover", "checkpoint"}
    /\ \/ /\ CommitPayload(runState)
           /\ worker' = (IF worker = "recover" THEN "reingest" ELSE "retire")
           /\ UNCHANGED <<tasks, copied, drainResult, faults>>
       \/ /\ faults < MaxFaults /\ faults' = faults + 1
           /\ worker' = "head" /\ tasks' = Tail(tasks) /\ copied' = {}
           /\ drainResult' = "error"
           /\ UNCHANGED <<durableState, pending, durable>>
    /\ UNCHANGED <<runState, accepted, callbacks, queue, normalDrains,
                   finish, fenced, attempts>>

RetireHead ==
    /\ worker = "retire"
    /\ queue' = Tail(queue) /\ copied' = {} /\ worker' = "head"
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, pending, durable,
                   tasks, normalDrains, finish, fenced, drainResult, faults, attempts>>

CompleteWorker ==
    /\ tasks # <<>> /\ worker = "head" /\ queue = <<>>
    /\ drainResult' = (IF Head(tasks) = "durable" THEN "ok" ELSE drainResult)
    /\ tasks' = Tail(tasks)
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, worker, copied, normalDrains, finish, fenced, faults, attempts>>

FinishDrainReturns ==
    /\ finish = "waiting" /\ drainResult \in {"ok", "error"}
    /\ finish' = (IF drainResult = "ok" THEN "save" ELSE "idle")
    /\ UNCHANGED <<runState, durableState, accepted, callbacks, queue, pending,
                   durable, tasks, worker, copied, normalDrains, fenced, drainResult, faults, attempts>>

Save ==
    /\ finish = "save" /\ runState \in {"saving", "finishing"}
    /\ finish' = "idle"
    /\ LET destination == IF runState = "finishing" THEN "reviewing" ELSE "saved" IN
       \/ /\ CommitPayload(destination) /\ runState' = destination /\ UNCHANGED faults
       \/ /\ faults < MaxFaults /\ faults' = faults + 1
           /\ runState' = (IF PublishBeforeCommit THEN destination ELSE runState)
           /\ UNCHANGED <<durableState, pending, durable>>
    /\ UNCHANGED <<accepted, callbacks, queue, tasks, worker, copied, normalDrains,
                   fenced, drainResult, attempts>>

CompleteReview ==
    /\ finish = "idle" /\ runState = "reviewing"
    /\ \/ \E destination \in {"saved", "discarded"}:
              /\ CommitPayload(destination) /\ runState' = destination /\ UNCHANGED faults
       \/ /\ faults < MaxFaults /\ faults' = faults + 1
           /\ UNCHANGED <<runState, durableState, pending, durable>>
    /\ UNCHANGED <<accepted, callbacks, queue, tasks, worker, copied, normalDrains,
                   finish, fenced, drainResult, attempts>>

ResumeReview ==
    /\ finish = "idle" /\ runState = "reviewing" /\ attempts < MaxAttempts
    /\ queue = <<>> /\ tasks = <<>> /\ fenced
    /\ \/ /\ CommitPayload("recording") /\ runState' = "recording"
          /\ fenced' = FALSE /\ UNCHANGED faults
       \/ /\ faults < MaxFaults /\ faults' = faults + 1
          /\ UNCHANGED <<runState, durableState, pending, durable, fenced>>
    /\ UNCHANGED <<accepted, callbacks, queue, tasks, worker, copied,
                   normalDrains, finish, drainResult, attempts>>

TimerCheckpoint ==
    /\ runState \notin {"saved", "discarded"}
    /\ \/ /\ CommitPayload(runState) /\ UNCHANGED faults
       \/ /\ faults < MaxFaults /\ faults' = faults + 1
           /\ UNCHANGED <<durableState, pending, durable>>
    /\ UNCHANGED <<runState, accepted, callbacks, queue, tasks, worker, copied,
                   normalDrains, finish, fenced, drainResult, attempts>>

Rest == /\ finish = "idle" /\ (runState \in {"saved", "discarded"} \/ attempts = MaxAttempts)
        /\ UNCHANGED vars

Next == AcceptCallback \/ InstallNormalDrain \/ BeginFinish \/ StopFence
        \/ InstallFinishDrain \/ CopyHead \/ Ingest \/ BacklogFull
        \/ WorkerCheckpoint \/ RetireHead \/ CompleteWorker \/ FinishDrainReturns
        \/ Save \/ CompleteReview \/ ResumeReview \/ TimerCheckpoint \/ Rest

SavedMeansDurable == runState \in {"reviewing", "saved"} =>
                        /\ durableState = runState
                        /\ accepted \subseteq durable

NoNonemptySave == ~(runState = "saved" /\ accepted # {})
NoRetriedNonemptySave == ~(runState = "saved" /\ accepted # {} /\ faults = 1 /\ attempts = 2)

=============================================================================
