package main

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"sync"
)

// Resumable uploads for large files (audio, images). The client sends the
// ciphertext in chunks with Upload-Offset; HEAD reports the committed offset.
// On complete the staged file is moved (not copied) into blob storage.

var uploadIDRE = regexp.MustCompile(`^[0-9a-f]{32}$`)

const maxChunkBytes = 16 << 20
const maxOpenUploads = 8

type uploadSpec struct {
	FileID string      `json:"fileId,omitempty"` // replace content of an existing file
	Create *createSpec `json:"create,omitempty"` // or create a new file
	Meta   string      `json:"meta,omitempty"`   // optional new meta on replace
	Size   int64       `json:"size"`
	SHA256 string      `json:"sha256"`
}

func (s *server) lockUpload(id string) func() {
	s.uploadMu.Lock()
	m, ok := s.uploadLk[id]
	if !ok {
		m = &sync.Mutex{}
		s.uploadLk[id] = m
	}
	s.uploadMu.Unlock()
	m.Lock()
	return m.Unlock
}

func (s *server) beginUpload(w http.ResponseWriter, r *http.Request, u user) {
	var b uploadSpec
	if !readJSON(w, r, maxMetaBytes*2+4096, &b) {
		return
	}
	ok := b.Size > 0 && b.Size <= s.cfg.maxFileBytes && hexRE.MatchString(b.SHA256) &&
		(b.FileID == "") != (b.Create == nil) && (b.Meta == "" || validMeta(b.Meta))
	if ok && b.Create != nil {
		ok = b.Create.valid() && !b.Create.Folder && b.Create.Content == "" && b.Meta == ""
	}
	if ok && b.FileID != "" {
		ok = fileIDRE.MatchString(b.FileID)
	}
	if !ok {
		problem(w, 400, "invalid_upload")
		return
	}
	ctx := r.Context()
	if b.FileID != "" {
		var folder bool
		if err := s.db.QueryRowContext(ctx, "SELECT folder FROM files WHERE id=?", b.FileID).Scan(&folder); err != nil || folder {
			problem(w, 404, "not_found")
			return
		}
	} else if b.Create.Parent != "" && !s.isFolder(ctx, b.Create.Parent) {
		problem(w, 404, "parent_not_found")
		return
	} else if b.Create.ID != "" && s.fileExists(ctx, b.Create.ID) {
		problem(w, 409, "file_exists")
		return
	}
	var open int
	if err := s.db.QueryRowContext(ctx, "SELECT count(*) FROM uploads WHERE user_id=? AND done_file IS NULL", u.ID).Scan(&open); err != nil {
		fail(w, err)
		return
	}
	if open >= maxOpenUploads {
		problem(w, 429, "too_many_uploads")
		return
	}
	if err := s.reserve(ctx, b.Size); err != nil {
		quotaProblem(w, err)
		return
	}
	spec, _ := json.Marshal(b)
	id := randomHex(16)
	var fileID any
	if b.FileID != "" {
		fileID = b.FileID
	}
	if _, err := s.db.ExecContext(ctx, "INSERT INTO uploads(id,user_id,file_id,spec,size,sha256,created) VALUES(?,?,?,?,?,?,?)",
		id, u.ID, fileID, string(spec), b.Size, b.SHA256, nowMillis()); err != nil {
		fail(w, err)
		return
	}
	reply(w, 201, map[string]any{"id": id, "offset": 0})
}

func (s *server) loadUpload(r *http.Request, u user) (id string, received, size int64, err error) {
	id = r.PathValue("id")
	if !uploadIDRE.MatchString(id) {
		return id, 0, 0, sql.ErrNoRows
	}
	err = s.db.QueryRowContext(r.Context(), "SELECT received,size FROM uploads WHERE id=? AND user_id=?", id, u.ID).Scan(&received, &size)
	return
}

func (s *server) uploadStatus(w http.ResponseWriter, r *http.Request, u user) {
	_, received, size, err := s.loadUpload(r, u)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(received, 10))
	w.Header().Set("Upload-Length", strconv.FormatInt(size, 10))
	w.WriteHeader(204)
}

func (s *server) patchUpload(w http.ResponseWriter, r *http.Request, u user) {
	unlock := s.lockUpload(r.PathValue("id"))
	defer unlock()
	id, received, size, err := s.loadUpload(r, u)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	offset, err := strconv.ParseInt(r.Header.Get("Upload-Offset"), 10, 64)
	length := r.ContentLength
	if err != nil || length < 1 || length > maxChunkBytes {
		problem(w, 400, "invalid_chunk")
		return
	}
	if offset != received || length > size-received {
		w.Header().Set("Upload-Offset", strconv.FormatInt(received, 10))
		problem(w, 409, "offset_conflict")
		return
	}
	f, err := os.OpenFile(s.stagePath(id), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		fail(w, err)
		return
	}
	defer f.Close()
	// Drop bytes written after the last committed offset (crash before commit).
	if err = f.Truncate(received); err == nil {
		_, err = f.Seek(received, io.SeekStart)
	}
	if err != nil {
		fail(w, err)
		return
	}
	n, err := io.CopyN(f, http.MaxBytesReader(w, r.Body, length), length)
	if err != nil || n != length {
		_ = f.Truncate(received)
		problem(w, 400, "incomplete_chunk")
		return
	}
	if err = f.Sync(); err != nil {
		fail(w, err)
		return
	}
	if _, err = s.db.ExecContext(r.Context(), "UPDATE uploads SET received=? WHERE id=?", received+length, id); err != nil {
		fail(w, err)
		return
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(received+length, 10))
	w.WriteHeader(204)
}

func (s *server) cancelUpload(w http.ResponseWriter, r *http.Request, u user) {
	unlock := s.lockUpload(r.PathValue("id"))
	defer unlock()
	id := r.PathValue("id")
	if !uploadIDRE.MatchString(id) {
		w.WriteHeader(204)
		return
	}
	if _, err := s.db.ExecContext(r.Context(), "DELETE FROM uploads WHERE id=? AND user_id=?", id, u.ID); err != nil {
		fail(w, err)
		return
	}
	_ = os.Remove(s.stagePath(id))
	w.WriteHeader(204)
}

func (s *server) finishUpload(w http.ResponseWriter, r *http.Request, u user) {
	unlock := s.lockUpload(r.PathValue("id"))
	defer unlock()
	id, received, size, err := s.loadUpload(r, u)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	ctx := r.Context()
	var raw, sum string
	var done sql.NullString
	if err = s.db.QueryRowContext(ctx, "SELECT spec, sha256, done_file FROM uploads WHERE id=?", id).Scan(&raw, &sum, &done); err != nil {
		fail(w, err)
		return
	}
	if done.Valid { // retried after a lost response
		f, err := s.loadFile(ctx, s.db, done.String, u)
		if err != nil {
			problem(w, 404, "not_found")
			return
		}
		reply(w, 201, f)
		return
	}
	if received != size {
		problem(w, 409, "upload_incomplete")
		return
	}
	var spec uploadSpec
	if err = json.Unmarshal([]byte(raw), &spec); err != nil {
		fail(w, err)
		return
	}
	stage := s.stagePath(id)
	if err = verifyFile(stage, size, sum); err != nil {
		problem(w, 422, "checksum_mismatch")
		return
	}
	if err = checkCiphertextFile(stage, size); err != nil {
		problem(w, 422, "invalid_ciphertext")
		return
	}
	blob, err := s.adoptBlob(stage, false)
	if err != nil {
		fail(w, err)
		return
	}
	var f fileJSON
	if spec.FileID != "" {
		var meta *string
		if spec.Meta != "" {
			meta = &spec.Meta
		}
		f, err = s.replaceContent(ctx, spec.FileID, blob, size, meta, u)
	} else {
		id := spec.Create.ID
		if id == "" {
			id = newFileID()
		}
		f, err = s.insertFile(ctx, id, *spec.Create, blob, size, u, nowMillis())
	}
	if err != nil {
		// Put the bytes back so the client can retry completion.
		_ = os.Rename(s.blobPath(blob), stage)
		if errors.Is(err, sql.ErrNoRows) {
			problem(w, 404, "not_found")
			return
		}
		fail(w, err)
		return
	}
	// Kept (as done) until housekeeping, so a retried "complete" is idempotent.
	_, _ = s.db.ExecContext(ctx, "UPDATE uploads SET done_file=? WHERE id=?", f.ID, id)
	reply(w, 201, f)
}

func verifyFile(path string, size int64, sum string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, f)
	if err != nil {
		return err
	}
	if n != size || hex.EncodeToString(h.Sum(nil)) != sum {
		return errors.New("checksum mismatch")
	}
	return nil
}
