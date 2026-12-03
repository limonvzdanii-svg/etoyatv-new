-- Shared Express session storage for the main site and admin app.
-- Column names mirror express-mysql-session's default table schema.
-- expires is stored as a Unix timestamp in milliseconds by this Worker API.
CREATE TABLE IF NOT EXISTS sessions (
  session_id TEXT PRIMARY KEY NOT NULL,
  expires INTEGER NOT NULL,
  data TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires);
