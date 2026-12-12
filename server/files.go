package main

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// fileJSON is what clients see. Everything human-readable lives in Meta,
// which is ciphertext produced by the client.
type fileJSON struct {
	ID       string   `json:"id"`
	Parents  []string `json:"parents"`
	Folder   bool     `json:"folder"`
	NameTag  string   `json:"nameTag"`
	Meta     string   `json:"meta"`
	Size     int64    `json:"size"`
	Version  int64    `json:"version"`
	Created  int64    `json:"created"`
	Modified int64    `json:"modified"`
	Owner    *owner   `json:"owner,omitempty"`
	Trashed  bool     `json:"trashed"`
	CanTrash bool     `json:"canTrash"`
}

type owner struct {
	Email string `json:"email,omitempty"`
	Name  string `json:"name,omitempty"`
}

var (
	// Drive IDs are URL-safe base64-ish; new IDs use the same alphabet.
	fileIDRE = regexp.MustCompile(`^[A-Za-z0-9_-]{8,128}$`)
	// name tags are client-side HMACs (hex) so the server can match names it cannot read.
	tagRE = regexp.MustCompile(`^[0-9a-f]{32,64}$`)
)

const maxMetaBytes = 64 << 10   // encoded meta ciphertext
const maxInlineBytes = 16 << 20 // PUT content body; larger files use uploads

func newFileID() string {
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
	b := []byte(randomHex(33))
	out := make([]byte, 33)
	for i := range out {
		v, _ := strconv.ParseUint(string(b[i*2:i*2+2]), 16, 8)
		out[i] = alphabet[v%64]
	}
	return "v" + string(out)
}

const fileColumns = `f.id, coalesce(f.parent,''), f.folder, f.name_tag, f.meta, f.size, f.version, f.created, f.modified,
	coalesce(u.email,''), coalesce(u.display_name,''), coalesce(f.owner_id,''), f.trashed`

const fileFrom = ` FROM files f LEFT JOIN users u ON u.id=f.owner_id `

func scanFile(row interface{ Scan(...any) error }, viewer user) (fileJSON, error) {
	var f fileJSON
	var parent, email, name, ownerID string
	err := row.Scan(&f.ID, &parent, &f.Folder, &f.NameTag, &f.Meta, &f.Size, &f.Version, &f.Created, &f.Modified,
		&email, &name, &ownerID, &f.Trashed)
	if err != nil {
		return f, err
	}
	f.Parents = []string{}
	if parent != "" {
		f.Parents = []string{parent}
	}
	if email != "" || name != "" {
		f.Owner = &owner{Email: email, Name: name}
	}
	f.CanTrash = canDelete(viewer, ownerID)
	return f, nil
}

// canDelete mirrors Drive: the owner (uploader) or a library admin may trash/delete.
// Imported files whose Drive owner has no account belong to the admins.
func canDelete(u user, ownerID string) bool {
	return (ownerID != "" && ownerID == u.ID) || u.Role == "owner" || u.Role == "admin"
}

func (s *server) loadFile(ctx context.Context, q interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}, id string, viewer user) (fileJSON, error) {
	return scanFile(q.QueryRowContext(ctx, "SELECT "+fileColumns+fileFrom+"WHERE f.id=?", id), viewer)
}

func (s *server) getFile(w http.ResponseWriter, r *http.Request, u user) {
	f, err := s.loadFile(r.Context(), s.db, r.PathValue("id"), u)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, f)
}

// listFiles: ?parent=ID (children), ?nameTag=TAG (search), both may combine.
// trashed files are hidden unless ?trashed=true. order=modified_desc for search.
func (s *server) listFiles(w http.ResponseWriter, r *http.Request, u user) {
	q := r.URL.Query()
	parent, tag := q.Get("parent"), q.Get("nameTag")
	if parent == "" && tag == "" {
		problem(w, 400, "parent_or_name_tag_required")
		return
	}
	if (parent != "" && !fileIDRE.MatchString(parent)) || (tag != "" && !tagRE.MatchString(tag)) {
		problem(w, 400, "invalid_query")
		return
	}
	where, args := []string{"f.trashed=?"}, []any{q.Get("trashed") == "true"}
	if parent != "" {
		where, args = append(where, "f.parent=?"), append(args, parent)
	}
	if tag != "" {
		where, args = append(where, "f.name_tag=?"), append(args, tag)
	}
	order := "f.created, f.id"
	if q.Get("order") == "modified_desc" {
		order = "f.modified DESC, f.id"
	}
	limit := 100000
	if v, err := strconv.Atoi(q.Get("limit")); err == nil && v > 0 && v < limit {
		limit = v
	}
	rows, err := s.db.QueryContext(r.Context(),
		"SELECT "+fileColumns+fileFrom+"WHERE "+strings.Join(where, " AND ")+" ORDER BY "+order+" LIMIT ?",
		append(args, limit)...)
	if err != nil {
		fail(w, err)
		return
	}
	defer rows.Close()
	out := []fileJSON{}
	for rows.Next() {
		f, err := scanFile(rows, u)
		if err != nil {
			fail(w, err)
			return
		}
		out = append(out, f)
	}
	if err := rows.Err(); err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, map[string]any{"files": out})
}

type createSpec struct {
	// ID is chosen by the client: contents and meta are encrypted bound to it
	// before the server sees them. Optional for folders.
	ID      string `json:"id,omitempty"`
	Parent  string `json:"parent"`
	Folder  bool   `json:"folder"`
	NameTag string `json:"nameTag"`
	Meta    string `json:"meta"`
	Content string `json:"content,omitempty"` // base64 ciphertext for small files
}

func (c createSpec) valid() bool {
	return (c.ID == "" || fileIDRE.MatchString(c.ID)) && (c.Parent == "" || fileIDRE.MatchString(c.Parent)) && tagRE.MatchString(c.NameTag) && validMeta(c.Meta) &&
		!(c.Folder && c.Content != "")
}

func validMeta(m string) bool {
	if m == "" || len(m) > maxMetaBytes {
		return false
	}
	_, err := base64.StdEncoding.DecodeString(m)
	return err == nil
}

// createFile makes a folder or a file. Small file contents may come inline;
// large ones are created through /v1/uploads.
func (s *server) createFile(w http.ResponseWriter, r *http.Request, u user) {
	var c createSpec
	if !readJSON(w, r, maxInlineBytes*4/3+maxMetaBytes+4096, &c) || !c.valid() {
		if r.Context().Err() == nil {
			problem(w, 400, "invalid_file")
		}
		return
	}
	var content []byte
	if c.Content != "" {
		var err error
		if content, err = base64.StdEncoding.DecodeString(c.Content); err != nil || int64(len(content)) > maxInlineBytes {
			problem(w, 400, "invalid_content")
			return
		}
	}
	ctx := r.Context()
	if c.Parent != "" && !s.isFolder(ctx, c.Parent) {
		problem(w, 404, "parent_not_found")
		return
	}
	id := c.ID
	if id == "" {
		id = newFileID()
	} else if s.fileExists(ctx, id) {
		problem(w, 409, "file_exists")
		return
	}
	var blob string
	if len(content) > 0 {
		if err := checkCiphertext(content); err != nil {
			problem(w, 422, "invalid_ciphertext")
			return
		}
		if err := s.reserve(ctx, int64(len(content))); err != nil {
			quotaProblem(w, err)
			return
		}
		var err error
		if blob, err = s.writeBlob(content); err != nil {
			fail(w, err)
			return
		}
	}
	f, err := s.insertFile(ctx, id, c, blob, int64(len(content)), u, nowMillis())
	if err != nil {
		s.removeBlob(blob)
		fail(w, err)
		return
	}
	reply(w, 201, f)
}

func (s *server) insertFile(ctx context.Context, id string, c createSpec, blob string, size int64, u user, at int64) (fileJSON, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fileJSON{}, err
	}
	defer tx.Rollback()
	var parent any
	if c.Parent != "" {
		parent = c.Parent
	}
	var blobArg any
	if blob != "" {
		blobArg = blob
	}
	if _, err = tx.ExecContext(ctx,
		`INSERT INTO files(id,parent,folder,name_tag,meta,size,blob,version,created,modified,owner_id)
		 VALUES(?,?,?,?,?,?,?,1,?,?,?)`, id, parent, c.Folder, c.NameTag, c.Meta, size, blobArg, at, at, u.ID); err != nil {
		return fileJSON{}, err
	}
	if err = recordChange(ctx, tx, id, false, c.Parent); err != nil {
		return fileJSON{}, err
	}
	f, err := s.loadFile(ctx, tx, id, u)
	if err != nil {
		return f, err
	}
	return f, tx.Commit()
}

func (s *server) fileExists(ctx context.Context, id string) bool {
	var exists bool
	_ = s.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM files WHERE id=?)", id).Scan(&exists)
	return exists
}

func (s *server) isFolder(ctx context.Context, id string) bool {
	var folder bool
	err := s.db.QueryRowContext(ctx, "SELECT folder FROM files WHERE id=?", id).Scan(&folder)
	return err == nil && folder
}

type patchSpec struct {
	NameTag *string `json:"nameTag"`
	Meta    *string `json:"meta"`
	Trashed *bool   `json:"trashed"`
	Parent  *string `json:"parent"`
}

func (s *server) patchFile(w http.ResponseWriter, r *http.Request, u user) {
	var p patchSpec
	if !readJSON(w, r, maxMetaBytes+4096, &p) {
		return
	}
	if (p.NameTag != nil && !tagRE.MatchString(*p.NameTag)) || (p.Meta != nil && !validMeta(*p.Meta)) ||
		(p.Parent != nil && *p.Parent != "" && !fileIDRE.MatchString(*p.Parent)) {
		problem(w, 400, "invalid_patch")
		return
	}
	ctx := r.Context()
	id := r.PathValue("id")
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		fail(w, err)
		return
	}
	defer tx.Rollback()
	var ownerID, oldParent string
	err = tx.QueryRowContext(ctx, "SELECT coalesce(owner_id,''), coalesce(parent,'') FROM files WHERE id=?", id).Scan(&ownerID, &oldParent)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	if p.Trashed != nil && !canDelete(u, ownerID) {
		problem(w, 403, "forbidden")
		return
	}
	sets, args := []string{"version=version+1", "modified=?"}, []any{nowMillis()}
	if p.NameTag != nil {
		sets, args = append(sets, "name_tag=?"), append(args, *p.NameTag)
	}
	if p.Meta != nil {
		sets, args = append(sets, "meta=?"), append(args, *p.Meta)
	}
	if p.Trashed != nil {
		sets, args = append(sets, "trashed=?"), append(args, *p.Trashed)
	}
	parents := []string{oldParent}
	if p.Parent != nil {
		if *p.Parent == id || (*p.Parent != "" && !folderInTx(ctx, tx, *p.Parent)) {
			problem(w, 400, "invalid_parent")
			return
		}
		var np any
		if *p.Parent != "" {
			np = *p.Parent
		}
		sets, args = append(sets, "parent=?"), append(args, np)
		parents = append(parents, *p.Parent)
	}
	if _, err = tx.ExecContext(ctx, "UPDATE files SET "+strings.Join(sets, ",")+" WHERE id=?", append(args, id)...); err != nil {
		fail(w, err)
		return
	}
	if err = recordChange(ctx, tx, id, false, parents...); err != nil {
		fail(w, err)
		return
	}
	f, err := s.loadFile(ctx, tx, id, u)
	if err != nil {
		fail(w, err)
		return
	}
	if err = tx.Commit(); err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, f)
}

func folderInTx(ctx context.Context, tx *sql.Tx, id string) bool {
	var folder bool
	return tx.QueryRowContext(ctx, "SELECT folder FROM files WHERE id=?", id).Scan(&folder) == nil && folder
}

// deleteFile removes a file permanently (Drive "delete"); folders must be empty.
func (s *server) deleteFile(w http.ResponseWriter, r *http.Request, u user) {
	ctx := r.Context()
	id := r.PathValue("id")
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		fail(w, err)
		return
	}
	defer tx.Rollback()
	var ownerID, parent string
	var blob sql.NullString
	err = tx.QueryRowContext(ctx, "SELECT coalesce(owner_id,''), coalesce(parent,''), blob FROM files WHERE id=?", id).Scan(&ownerID, &parent, &blob)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	if !canDelete(u, ownerID) {
		problem(w, 403, "forbidden")
		return
	}
	var children int
	if err = tx.QueryRowContext(ctx, "SELECT count(*) FROM files WHERE parent=?", id).Scan(&children); err != nil {
		fail(w, err)
		return
	}
	if children > 0 {
		problem(w, 409, "folder_not_empty")
		return
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM files WHERE id=?", id); err != nil {
		fail(w, err)
		return
	}
	if err = recordChange(ctx, tx, id, true, parent); err != nil {
		fail(w, err)
		return
	}
	if err = tx.Commit(); err != nil {
		fail(w, err)
		return
	}
	s.removeBlob(blob.String) // after commit: a failed transaction keeps the data
	w.WriteHeader(204)
}

// readContent streams ciphertext with HTTP Range support (single ranges).
func (s *server) readContent(w http.ResponseWriter, r *http.Request, u user) {
	var blob sql.NullString
	var size, version int64
	var folder bool
	err := s.db.QueryRowContext(r.Context(), "SELECT blob, size, version, folder FROM files WHERE id=?",
		r.PathValue("id")).Scan(&blob, &size, &version, &folder)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && folder) {
		problem(w, 404, "not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	if strings.Contains(r.Header.Get("Range"), ",") {
		problem(w, 416, "multiple_ranges_unsupported")
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("ETag", fmt.Sprintf(`"v%d"`, version))
	w.Header().Set("X-Cavey-Version", strconv.FormatInt(version, 10))
	if !blob.Valid || size == 0 {
		http.ServeContent(w, r, "", time.Time{}, strings.NewReader(""))
		return
	}
	f, err := os.Open(s.blobPath(blob.String))
	if err != nil {
		problem(w, 503, "storage_unavailable")
		return
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil || st.Size() != size {
		problem(w, 503, "storage_unavailable")
		return
	}
	http.ServeContent(w, r, "", time.Time{}, f)
}

// writeContent replaces a file's content with a small ciphertext body
// (JSON documents such as library.json). The version always increases.
func (s *server) writeContent(w http.ResponseWriter, r *http.Request, u user) {
	ctx := r.Context()
	id := r.PathValue("id")
	if r.ContentLength > maxInlineBytes {
		problem(w, 413, "use_uploads")
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxInlineBytes))
	if err != nil {
		problem(w, 413, "use_uploads")
		return
	}
	if len(body) > 0 {
		if err := checkCiphertext(body); err != nil {
			problem(w, 422, "invalid_ciphertext")
			return
		}
	}
	var folder bool
	var oldSize int64
	if err := s.db.QueryRowContext(ctx, "SELECT folder, size FROM files WHERE id=?", id).Scan(&folder, &oldSize); err != nil || folder {
		problem(w, 404, "not_found")
		return
	}
	if extra := int64(len(body)) - oldSize; extra > 0 {
		if err := s.reserve(ctx, extra); err != nil {
			quotaProblem(w, err)
			return
		}
	}
	blob := ""
	if len(body) > 0 {
		if blob, err = s.writeBlob(body); err != nil {
			fail(w, err)
			return
		}
	}
	var meta *string
	if m := r.Header.Get("X-Cavey-Meta"); m != "" {
		if !validMeta(m) {
			s.removeBlob(blob)
			problem(w, 400, "invalid_meta")
			return
		}
		meta = &m
	}
	f, err := s.replaceContent(ctx, id, blob, int64(len(body)), meta, u)
	if err != nil {
		s.removeBlob(blob)
		if errors.Is(err, sql.ErrNoRows) {
			problem(w, 404, "not_found")
			return
		}
		fail(w, err)
		return
	}
	reply(w, 200, f)
}

// replaceContent swaps the blob of a file in one transaction and removes the
// previous blob after commit.
func (s *server) replaceContent(ctx context.Context, id, blob string, size int64, meta *string, u user) (fileJSON, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fileJSON{}, err
	}
	defer tx.Rollback()
	var old sql.NullString
	var parent string
	if err = tx.QueryRowContext(ctx, "SELECT blob, coalesce(parent,'') FROM files WHERE id=? AND NOT folder", id).Scan(&old, &parent); err != nil {
		return fileJSON{}, err
	}
	var blobArg any
	if blob != "" {
		blobArg = blob
	}
	q, args := "UPDATE files SET blob=?, size=?, version=version+1, modified=?", []any{blobArg, size, nowMillis()}
	if meta != nil {
		q, args = q+", meta=?", append(args, *meta)
	}
	if _, err = tx.ExecContext(ctx, q+" WHERE id=?", append(args, id)...); err != nil {
		return fileJSON{}, err
	}
	if err = recordChange(ctx, tx, id, false, parent); err != nil {
		return fileJSON{}, err
	}
	f, err := s.loadFile(ctx, tx, id, u)
	if err != nil {
		return f, err
	}
	if err = tx.Commit(); err != nil {
		return f, err
	}
	if old.Valid && old.String != blob {
		s.removeBlob(old.String)
	}
	return f, nil
}

// ---- change feed (Drive changes API equivalent) ----

func recordChange(ctx context.Context, tx *sql.Tx, id string, removed bool, parents ...string) error {
	ps := []string{}
	for _, p := range parents {
		if p != "" {
			ps = append(ps, p)
		}
	}
	raw, _ := json.Marshal(ps)
	_, err := tx.ExecContext(ctx, "INSERT INTO changes(file_id,parents,removed,at) VALUES(?,?,?,?)", id, string(raw), removed, nowMillis())
	return err
}

func (s *server) changesStart(w http.ResponseWriter, r *http.Request, u user) {
	var seq int64
	if err := s.db.QueryRowContext(r.Context(), "SELECT coalesce(max(seq),0) FROM changes").Scan(&seq); err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, map[string]string{"cursor": strconv.FormatInt(seq, 10)})
}

func (s *server) listChanges(w http.ResponseWriter, r *http.Request, u user) {
	after, err := strconv.ParseInt(r.URL.Query().Get("cursor"), 10, 64)
	if err != nil || after < 0 {
		problem(w, 400, "invalid_cursor")
		return
	}
	const page = 1000
	rows, err := s.db.QueryContext(r.Context(), "SELECT seq,file_id,parents,removed FROM changes WHERE seq>? ORDER BY seq LIMIT ?", after, page+1)
	if err != nil {
		fail(w, err)
		return
	}
	defer rows.Close()
	type change struct {
		FileID  string   `json:"fileId"`
		Parents []string `json:"parents"`
		Removed bool     `json:"removed"`
	}
	out := []change{}
	last := after
	more := false
	for rows.Next() {
		var c change
		var seq int64
		var parents string
		if err := rows.Scan(&seq, &c.FileID, &parents, &c.Removed); err != nil {
			fail(w, err)
			return
		}
		if len(out) == page {
			more = true
			break
		}
		_ = json.Unmarshal([]byte(parents), &c.Parents)
		out = append(out, c)
		last = seq
	}
	reply(w, 200, map[string]any{"changes": out, "cursor": strconv.FormatInt(last, 10), "more": more})
}
