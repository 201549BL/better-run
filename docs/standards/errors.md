# Errors

An error is part of the interface. It should tell the reader what failed, why, and what to do next.

## Which kind

| What happened | What to do |
| --- | --- |
| The caller can act on it: signed out, conflict, no private storage | Return a typed error with its own case |
| A dependency is down | Keep the work, and retry it later |
| A bug: something that can't happen did | Let it surface. Don't catch it |
| We don't know: a timeout, or a lost answer | Say it's unknown. Never report it as a failure, a success or zero |

## Writing one

- **End the type's name in `Error`.** In TypeScript the tag leaves it out: `InvalidAssertionRequestError` has the tag `"InvalidAssertionRequest"`. Never rename a tag or code once it's saved or sent: stored data and clients match on it.
- **One case for each thing a caller handles differently.** Put the details in typed fields, not only in the message.
- **Say in the signature what can fail** where callers act on it: `throws(StoreError)` in Swift, a sealed result in Kotlin, `Result` in Rust, and the error channel in Effect.
- **Keep the cause** for diagnostics.
- **Match cases by name.** Don't use a catch-all that turns every failure into one message: a new case should break the build until someone decides what it means.
- `try?` and an empty `catch` need a comment that says why the failure doesn't matter.

## Messages people see

- Say what failed, the most specific reason, and the next step.
- Suggest trying again only when a retry is safe.
- Say "your run is still on this iPhone" only when the code can prove it.
- Clear a message when the problem it describes is gone.
- Be calm and direct. No blame, jokes, internal names or raw system text. Diagnostics may show the raw text.

| Instead of | Write |
| --- | --- |
| Better Run could not complete the request. | Better Run couldn’t load your runs. Check your connection, then try again. |
| The operation couldn’t be completed. (SQLite error 13.) | This iPhone’s storage is full. Free some space, then tap Retry. |

## Across a public boundary

- Translate internal errors into a small public set, each with a stable code.
- Never expose tokens, keys, server responses or a runner's data. Keep them out of logs too.
- Choose the HTTP status by what it means to the caller: `400` fix the input, `401` sign in, `403` not allowed, `404` not found, `409` conflicts with the current state, `429` slow down, `500` our fault, `503` try later.
