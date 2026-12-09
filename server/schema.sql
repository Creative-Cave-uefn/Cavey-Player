CREATE TABLE IF NOT EXISTS cavey_users (
 id text PRIMARY KEY, username text NOT NULL UNIQUE,
 email text UNIQUE, password_hash text NOT NULL,
 role text NOT NULL CHECK (role IN ('owner','admin','member')),
 disabled boolean NOT NULL DEFAULT false,
 CHECK (username = lower(username) AND position('@' in username)=0),
 CHECK (email IS NULL OR (email=lower(email) AND position('@' in email)>0))
);
CREATE TABLE IF NOT EXISTS cavey_sessions (
 id text PRIMARY KEY, user_id text NOT NULL REFERENCES cavey_users(id) ON DELETE CASCADE,
 access_hash bytea NOT NULL UNIQUE, refresh_hash bytea NOT NULL UNIQUE,
 access_until timestamptz NOT NULL, refresh_until timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS cavey_sessions_expiry ON cavey_sessions(refresh_until);
-- One private company/library in the initial deployment. The exact legacy snapshot is
-- retained as a compatibility projection; mutations and revisions are server-owned.
CREATE TABLE IF NOT EXISTS cavey_library (
 id integer PRIMARY KEY CHECK(id=1), revision bigint NOT NULL DEFAULT 0,
 snapshot jsonb NOT NULL
);
INSERT INTO cavey_library(id,snapshot) VALUES(1,'{"v":1,"sources":[],"tracks":{},"playlists":[],"likes":{},"members":{},"edits":{},"hidden":[]}')
 ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS cavey_objects (
 id text PRIMARY KEY, sha256 text NOT NULL, size bigint NOT NULL CHECK(size>0),
 content_type text NOT NULL, kind text NOT NULL CHECK(kind IN ('audio','image','aux')),
 owner_id text REFERENCES cavey_users(id), metadata jsonb NOT NULL DEFAULT '{}',
 created_at timestamptz NOT NULL DEFAULT now(),
 CHECK (sha256 ~ '^[0-9a-f]{64}$')
);
CREATE TABLE IF NOT EXISTS cavey_uploads (
 id text PRIMARY KEY, user_id text NOT NULL REFERENCES cavey_users(id),
 size bigint NOT NULL CHECK(size>0), received bigint NOT NULL DEFAULT 0,
 sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
 kind text NOT NULL CHECK(kind IN ('audio','image')),
 content_type text NOT NULL, metadata jsonb NOT NULL,
 completed boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now(),
 CHECK(received>=0 AND received<=size)
);
CREATE TABLE IF NOT EXISTS cavey_changes (
 revision bigint PRIMARY KEY, user_id text REFERENCES cavey_users(id),
 op_id text, event jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(user_id,op_id)
);
CREATE TABLE IF NOT EXISTS cavey_legacy_imports (
 id text PRIMARY KEY, manifest jsonb NOT NULL, imported_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS cavey_security_mode (id integer PRIMARY KEY CHECK(id=1), e2ee_required boolean NOT NULL);

CREATE TABLE IF NOT EXISTS cavey_e2ee_head (
 id integer PRIMARY KEY CHECK(id=1), seq bigint NOT NULL DEFAULT 0,
 hash text NOT NULL DEFAULT repeat('0',64)
);
INSERT INTO cavey_e2ee_head(id) VALUES(1) ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS cavey_e2ee_journal (
 seq bigint PRIMARY KEY, op_id text NOT NULL UNIQUE,
 actor text NOT NULL REFERENCES cavey_users(id), previous text NOT NULL,
 hash text NOT NULL, ciphertext text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now()
);

-- Volatile status only: no listening history or room payload in change_log.
CREATE TABLE IF NOT EXISTS cavey_e2ee_presence (
 user_id text PRIMARY KEY REFERENCES cavey_users(id) ON DELETE CASCADE,
 ciphertext text NOT NULL,
 updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS cavey_e2ee_jam (
 id text PRIMARY KEY CHECK(id ~ '^[0-9a-f]{32}$'),
 host_id text NOT NULL UNIQUE REFERENCES cavey_users(id) ON DELETE CASCADE,
 seq bigint NOT NULL CHECK(seq>0),
 ciphertext text NOT NULL,
 updated_at timestamptz NOT NULL DEFAULT now(),
 expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS cavey_e2ee_jam_expiry ON cavey_e2ee_jam(expires_at);
