package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"

	"cavey/server/cryptoformat"
)

var errQuota = errors.New("storage quota exceeded")

// Blobs are stored under random names, never derived from client input.
func (s *server) blobPath(name string) string {
	return filepath.Join(s.cfg.dataDir, "blobs", name[:2], name)
}

func (s *server) stagePath(id string) string {
	return filepath.Join(s.cfg.dataDir, "staging", id)
}

// checkCiphertext accepts only Cavey v2 containers whose length matches the
// header. The server cannot authenticate them (no key); clients do that.
func checkCiphertext(b []byte) error {
	if len(b) < cryptoformat.V2HeaderSize {
		return errors.New("short ciphertext")
	}
	_, err := cryptoformat.ParseV2Header(b[:cryptoformat.V2HeaderSize], int64(len(b)))
	return err
}

func checkCiphertextFile(path string, size int64) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	raw := make([]byte, cryptoformat.V2HeaderSize)
	if _, err := io.ReadFull(f, raw); err != nil {
		return err
	}
	_, err = cryptoformat.ParseV2Header(raw, size)
	return err
}

// writeBlob stores bytes durably and returns the blob name.
func (s *server) writeBlob(b []byte) (string, error) {
	tmp, err := os.CreateTemp(filepath.Join(s.cfg.dataDir, "staging"), "inline-")
	if err != nil {
		return "", err
	}
	_, err = tmp.Write(b)
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(tmp.Name())
		return "", err
	}
	name, err := s.adoptBlob(tmp.Name(), false)
	if err != nil {
		os.Remove(tmp.Name())
	}
	return name, err
}

// adoptBlob moves (or hard-links, when keep is set) a file on the same
// filesystem into blob storage without copying its bytes.
func (s *server) adoptBlob(src string, keep bool) (string, error) {
	name := randomHex(16)
	dst := s.blobPath(name)
	if err := os.MkdirAll(filepath.Dir(dst), 0o700); err != nil {
		return "", err
	}
	var err error
	if keep {
		err = os.Link(src, dst)
	} else {
		err = os.Rename(src, dst)
	}
	if err != nil {
		return "", err
	}
	if d, err := os.Open(filepath.Dir(dst)); err == nil {
		_ = d.Sync()
		d.Close()
	}
	return name, nil
}

func (s *server) removeBlob(name string) {
	if name != "" {
		_ = os.Remove(s.blobPath(name))
	}
}

// usage returns stored ciphertext bytes plus bytes reserved by open uploads.
func (s *server) usage(ctx context.Context) (used, reserved int64, err error) {
	err = s.db.QueryRowContext(ctx,
		`SELECT (SELECT coalesce(sum(size),0) FROM files),
		        (SELECT coalesce(sum(size),0) FROM uploads WHERE done_file IS NULL)`).Scan(&used, &reserved)
	return
}

// reserve checks the logical quota for extra bytes. Small inline writes may
// race each other by a few MiB; the quota is set well below the disk size.
func (s *server) reserve(ctx context.Context, extra int64) error {
	if s.cfg.storageLimit == 0 {
		return nil
	}
	used, reserved, err := s.usage(ctx)
	if err != nil {
		return err
	}
	if used+reserved+extra > s.cfg.storageLimit {
		return errQuota
	}
	return nil
}

func quotaProblem(w http.ResponseWriter, err error) {
	if errors.Is(err, errQuota) {
		problem(w, 507, "storage_quota_exceeded")
		return
	}
	fail(w, err)
}

func (s *server) about(w http.ResponseWriter, r *http.Request, u user) {
	used, reserved, err := s.usage(r.Context())
	if err != nil {
		fail(w, err)
		return
	}
	out := map[string]any{"usedBytes": used, "reservedBytes": reserved, "user": u}
	if s.cfg.storageLimit > 0 {
		out["limitBytes"] = s.cfg.storageLimit
	}
	reply(w, 200, out)
}

// cliVerifyStorage checks that every file's blob exists, has the recorded
// size and a valid ciphertext header; it also reports orphaned blobs.
func (s *server) cliVerifyStorage(ctx context.Context, out io.Writer) error {
	rows, err := s.db.QueryContext(ctx, "SELECT id, blob, size FROM files WHERE blob IS NOT NULL")
	if err != nil {
		return err
	}
	known := map[string]bool{}
	var bad, checked int
	var total int64
	for rows.Next() {
		var id, blob string
		var size int64
		if err := rows.Scan(&id, &blob, &size); err != nil {
			rows.Close()
			return err
		}
		known[blob] = true
		checked++
		total += size
		st, err := os.Stat(s.blobPath(blob))
		if err != nil || st.Size() != size {
			fmt.Fprintf(out, "missing or wrong size: %s\n", id)
			bad++
			continue
		}
		if err := checkCiphertextFile(s.blobPath(blob), size); err != nil {
			fmt.Fprintf(out, "invalid ciphertext header: %s\n", id)
			bad++
		}
	}
	rows.Close()
	orphans := 0
	_ = filepath.WalkDir(filepath.Join(s.cfg.dataDir, "blobs"), func(p string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() && !known[d.Name()] {
			orphans++
		}
		return nil
	})
	fmt.Fprintf(out, "checked %d files (%d bytes), %d problems, %d orphaned blobs\n", checked, total, bad, orphans)
	if bad > 0 {
		return errors.New("storage verification failed")
	}
	return nil
}
