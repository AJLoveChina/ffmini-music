-- Cloudflare D1 schema for FFmini Music single-group sharing.
-- Each Google user (`owner_sub`) can have at most 1 active sharing group.

CREATE TABLE IF NOT EXISTS shares (
  owner_sub TEXT PRIMARY KEY,
  hash_id TEXT UNIQUE NOT NULL,
  name TEXT NOT NULL,
  manifest_file_id TEXT NOT NULL,
  track_count INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_shares_hash_id ON shares(hash_id);
