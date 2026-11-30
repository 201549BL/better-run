CREATE TABLE guidance_budget (
  account_id TEXT PRIMARY KEY NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  hour INTEGER NOT NULL,
  requests INTEGER NOT NULL CHECK (requests > 0)
);
