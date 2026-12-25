# Guarantees

Seven things the app must get right. Read this before working on recording, saving, uploading, deleting or signing in.

| | Guarantee | It's broken when |
| --- | --- | --- |
| **L1** | **Permission comes first.** A refused action never runs. | A run is uploaded to an account it wasn't recorded for. |
| **L2** | **Same action, same result.** Every way to do something gives the same outcome. | The iPhone and Android show a different pace for the same run. |
| **L3** | **Unknown stays unknown.** Missing evidence is never shown as a failure, a success or zero. | History couldn't be read, and the screen says "No saved runs yet". |
| **L4** | **One owner, safe retries.** Each fact has one source of truth. Repeating a request never repeats its effect. | A lost reply leads to a second copy of a run. |
| **L5** | **Unfinished work can be found.** After a crash, the app can list everything it still owes. | A delete was sent, the reply was lost, and nothing remembers it. |
| **L6** | **Removal is complete.** What's deleted is gone everywhere we said it would be. | A deleted run is uploaded again. |
| **L7** | **Checks can fail.** Every check has been seen to catch what it's for. A skipped check isn't a pass. | A test opens the wrong run and still reports success. |

## Showing that one holds

Test the case that should work and the one that should fail. Then say how strong the evidence is, what version it ran on and what it didn't cover:

| Label | Means |
| --- | --- |
| `proved` | Shown for every case, under stated assumptions |
| `property-tested` | Held for many generated inputs or histories |
| `example-tested` | Held for the cases we wrote |
| `lint-checked` | A tool rejects the known bad pattern |
| `review-only` | Someone read the code |
| `not-checked` | Nobody has, or the check was skipped |

A simulator can't prove what a phone in a pocket does, and a fake server can't prove what a real one does. Check those separately.

Adapted from the [Rat Stack specification](https://github.com/joelhooks/rat-stack/blob/4055f47b068eeb552352bdcbe4115700694bc521/SPEC.md) by Joel Hooks (MIT).
