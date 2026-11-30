CREATE TABLE runs (
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  run_id TEXT NOT NULL,
  declaration_sha256 TEXT NOT NULL CHECK (length(declaration_sha256) = 64),
  recording_sha256 TEXT NOT NULL CHECK (length(recording_sha256) = 64),
  recording_bytes INTEGER NOT NULL CHECK (recording_bytes BETWEEN 1 AND 67108864),
  recording_format INTEGER NOT NULL CHECK (recording_format IN (1, 2)),
  object_key TEXT NOT NULL UNIQUE,
  started_at_ms INTEGER NOT NULL,
  summary_json TEXT NOT NULL CHECK (json_valid(summary_json)),
  detail_json TEXT NOT NULL CHECK (json_valid(detail_json)),
  declared_at INTEGER NOT NULL DEFAULT (unixepoch()),
  saved_at INTEGER,
  PRIMARY KEY (account_id, run_id)
) STRICT;

CREATE INDEX runs_history ON runs (account_id, started_at_ms DESC, run_id DESC)
WHERE saved_at IS NOT NULL;
