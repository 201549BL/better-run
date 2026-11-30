/**
 * Logs an unexpected infrastructure failure before the caller replaces it with a generic
 * error. Response bodies never carry the cause, so this log is the only trace of it.
 */
export function logFailure(operation: string, cause: unknown): void {
  const error = cause instanceof Error
    ? { name: cause.name, message: cause.message, stack: cause.stack }
    : String(cause);

  console.error({ event: "infrastructure_failure", operation, error });
}

/** A `catch` handler for `Effect.tryPromise` that logs the cause and returns `failure`. */
export function loggedAs<E>(operation: string, failure: () => E) {
  return (cause: unknown): E => {
    logFailure(operation, cause);

    return failure();
  };
}
