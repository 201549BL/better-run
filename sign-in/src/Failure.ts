/**
 * A `catch` handler for `Effect.tryPromise` that logs the cause and returns `failure`. Responses
 * never carry the cause, so this log is the only trace of it.
 */
export function loggedAs<E>(operation: string, failure: () => E) {
  return (cause: unknown): E => {
    const error = cause instanceof Error
      ? { name: cause.name, message: cause.message, stack: cause.stack }
      : String(cause);

    console.error({ event: "infrastructure_failure", operation, error });

    return failure();
  };
}
