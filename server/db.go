package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

type server struct {
	cfg    config
	db     *sql.DB
	google *googleVerifier

	authSlots chan struct{} // bounds concurrent Argon2 work
	limitMu   sync.Mutex
	limits    map[string]attempt

	uploadMu sync.Mutex
	uploadLk map[string]*sync.Mutex // one writer per upload session
}

type attempt struct {
	count int
	until time.Time
}

const schemaVersion = 1

const schema = `
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

CREATE TABLE IF NOT EXISTS users (
  id            TEXT PRIMARY KEY,
  username      TEXT NOT NULL UNIQUE,
  email         TEXT UNIQUE,
  display_name  TEXT NOT NULL DEFAULT '',
  password_hash TEXT,
  role          TEXT NOT NULL CHECK (role IN ('owner','admin','member')),
  disabled      INTEGER NOT NULL DEFAULT 0,
  created       INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  access_hash   BLOB NOT NULL UNIQUE,
  refresh_hash  BLOB NOT NULL UNIQUE,
  access_until  INTEGER NOT NULL,
  refresh_until INTEGER NOT NULL,
  method        TEXT NOT NULL,
  created       INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions(user_id);

CREATE TABLE IF NOT EXISTS pairings (
  code_hash BLOB PRIMARY KEY,
  user_id   TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires   INTEGER NOT NULL
);

-- Drive-shaped tree of encrypted objects. meta is client ciphertext (base64)
-- holding the real name, MIME type, md5 and Cavey properties.
CREATE TABLE IF NOT EXISTS files (
  id        TEXT PRIMARY KEY,
  parent    TEXT,
  folder    INTEGER NOT NULL,
  name_tag  TEXT NOT NULL,
  meta      TEXT NOT NULL,
  size      INTEGER NOT NULL DEFAULT 0,
  blob      TEXT,
  version   INTEGER NOT NULL DEFAULT 1,
  created   INTEGER NOT NULL,
  modified  INTEGER NOT NULL,
  owner_id  TEXT REFERENCES users(id),
  trashed   INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS files_parent ON files(parent, trashed);
CREATE INDEX IF NOT EXISTS files_tag ON files(name_tag, trashed);

CREATE TABLE IF NOT EXISTS changes (
  seq     INTEGER PRIMARY KEY AUTOINCREMENT,
  file_id TEXT NOT NULL,
  parents TEXT NOT NULL,
  removed INTEGER NOT NULL,
  at      INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS uploads (
  id        TEXT PRIMARY KEY,
  user_id   TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  file_id   TEXT,
  spec      TEXT NOT NULL,
  size      INTEGER NOT NULL,
  sha256    TEXT NOT NULL,
  received  INTEGER NOT NULL DEFAULT 0,
  created   INTEGER NOT NULL,
  done_file TEXT -- set on completion so a retried "complete" returns the same file
);
`

func openServer(cfg config) (*server, error) {
	for _, dir := range []string{"", "blobs", "staging"} {
		if err := os.MkdirAll(filepath.Join(cfg.dataDir, dir), 0o700); err != nil {
			return nil, err
		}
	}
	dsn := "file:" + filepath.ToSlash(filepath.Join(cfg.dataDir, "cavey.db")) +
		"?_pragma=journal_mode(WAL)&_pragma=busy_timeout(10000)&_pragma=foreign_keys(1)&_pragma=synchronous(FULL)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	// One connection serialises writers; request handlers never hold a
	// transaction across network or large disk I/O.
	db.SetMaxOpenConns(1)
	if _, err = db.Exec(schema + invitesSchema); err != nil {
		db.Close()
		return nil, fmt.Errorf("schema: %w", err)
	}
	var v int
	err = db.QueryRow("SELECT CAST(value AS INTEGER) FROM meta WHERE key='schema'").Scan(&v)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		_, err = db.Exec("INSERT INTO meta(key,value) VALUES('schema',?)", schemaVersion)
	case err == nil && v > schemaVersion:
		err = fmt.Errorf("database schema %d is newer than this server (%d)", v, schemaVersion)
	}
	if err != nil {
		db.Close()
		return nil, err
	}
	return &server{
		cfg:       cfg,
		db:        db,
		google:    newGoogleVerifier(cfg.googleClients),
		authSlots: make(chan struct{}, 2),
		limits:    map[string]attempt{},
		uploadLk:  map[string]*sync.Mutex{},
	}, nil
}

func (s *server) close() { s.db.Close() }

func (s *server) cleanup(now time.Time) {
	ctx := context.Background()
	t := now.Unix()
	_, _ = s.db.ExecContext(ctx, "DELETE FROM sessions WHERE refresh_until<=?", t)
	_, _ = s.db.ExecContext(ctx, "DELETE FROM pairings WHERE expires<=?", t)
	_, _ = s.db.ExecContext(ctx, "DELETE FROM invites WHERE expires<=? OR uses_left<=0", t)
	// Abandoned uploads expire after a week; their reservation is released.
	rows, err := s.db.QueryContext(ctx, "SELECT id FROM uploads WHERE created<=?", now.Add(-7*24*time.Hour).UnixMilli())
	if err != nil {
		return
	}
	var stale []string
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			stale = append(stale, id)
		}
	}
	rows.Close()
	for _, id := range stale {
		if _, err := s.db.ExecContext(ctx, "DELETE FROM uploads WHERE id=?", id); err == nil {
			_ = os.Remove(s.stagePath(id))
		}
	}
}

func nowMillis() int64 { return time.Now().UnixMilli() }
