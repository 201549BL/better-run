/**
 * SQL predicate that is true while the session is valid and its account is active.
 * Bind the account ID as `?1` and the session ID as `?2`.
 *
 * Adapters put it in the same statement as their write, so a revoked session or a
 * deleting account cannot race the write.
 */
export const activeSessionSql = `
  EXISTS (
    SELECT 1 FROM accounts a
    JOIN device_sessions s ON s.account_id = a.id
    WHERE a.id = ?1 AND s.id = ?2 AND a.state = 'active'
      AND s.revoked_at IS NULL AND s.expires_at > unixepoch()
  )
`;
