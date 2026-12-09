CREATE TABLE run_deletions (
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  run_id TEXT NOT NULL,
  next_attempt_at INTEGER,
  recording_removed_at INTEGER,
  PRIMARY KEY (account_id, run_id)
) STRICT;

CREATE INDEX run_deletions_due ON run_deletions (next_attempt_at)
WHERE next_attempt_at IS NOT NULL;
