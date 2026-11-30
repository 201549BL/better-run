CREATE TABLE accounts (
  id TEXT NOT NULL PRIMARY KEY,
  state TEXT NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'deleting')),
  created_at INTEGER NOT NULL DEFAULT (unixepoch())
);

CREATE TABLE apple_identities (
  subject TEXT NOT NULL PRIMARY KEY,
  account_id TEXT NOT NULL UNIQUE REFERENCES accounts(id) ON DELETE CASCADE,
  refresh_credential TEXT,
  authorized_at INTEGER NOT NULL,
  valid_after INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE login_challenges (
  id TEXT NOT NULL PRIMARY KEY,
  nonce_sha256 TEXT NOT NULL CHECK (length(nonce_sha256) = 64),
  expires_at INTEGER NOT NULL
);

CREATE INDEX login_challenges_by_expiry ON login_challenges(expires_at);

CREATE TABLE device_sessions (
  id TEXT NOT NULL PRIMARY KEY,
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  secret_sha256 TEXT NOT NULL CHECK (length(secret_sha256) = 64),
  expires_at INTEGER NOT NULL,
  issued_at INTEGER NOT NULL DEFAULT (unixepoch()),
  revoked_at INTEGER
);

CREATE INDEX device_sessions_by_account ON device_sessions(account_id);
CREATE INDEX device_sessions_by_expiry ON device_sessions(expires_at);

CREATE TABLE recording_writes (
  id TEXT NOT NULL PRIMARY KEY,
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
);

CREATE INDEX recording_writes_by_account ON recording_writes(account_id, expires_at);

-- Keep the anonymous storage namespace after deleting account records so a
-- subsequent sweep can remove writes whose provider response was lost.
CREATE TABLE account_deletion_jobs (
  account_id TEXT NOT NULL PRIMARY KEY,
  next_attempt_at INTEGER NOT NULL,
  drain_until INTEGER NOT NULL,
  apple_revoked_at INTEGER,
  sweep_until INTEGER
);

CREATE INDEX account_deletion_jobs_due ON account_deletion_jobs(next_attempt_at);
