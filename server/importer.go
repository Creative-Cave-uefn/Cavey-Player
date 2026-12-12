package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Import of an encrypted Drive export prepared on a trusted machine
// (tools/migration): DIR/manifest.json plus DIR/blobs/<file id>.
//
// Blobs are MOVED into storage (rename on the same filesystem), never copied:
// the VPS has room for one copy of the library only. The command is resumable:
// files already imported are skipped, so a crash can be followed by a rerun.

type importManifest struct {
	Version int          `json:"version"`
	Files   []importFile `json:"files"`
}

type importFile struct {
	ID       string `json:"id"`
	Parent   string `json:"parent"`
	Folder   bool   `json:"folder"`
	NameTag  string `json:"nameTag"`
	Meta     string `json:"meta"`
	Size     int64  `json:"size"`
	SHA256   string `json:"sha256"`
	Created  int64  `json:"created"`
	Modified int64  `json:"modified"`
	Owner    string `json:"owner"` // Drive owner email; mapped to an account when one exists
}

func (s *server) cliImport(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("usage: import DIR  (DIR inside the data volume, with manifest.json and blobs/)")
	}
	dir := args[0]
	raw, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		return err
	}
	var m importManifest
	if err := json.Unmarshal(raw, &m); err != nil {
		return fmt.Errorf("manifest: %w", err)
	}
	if m.Version != 1 {
		return fmt.Errorf("unsupported manifest version %d", m.Version)
	}
	if err := validateImport(m); err != nil {
		return err
	}

	users := map[string]string{}
	rows, err := s.db.QueryContext(ctx, "SELECT id, email FROM users WHERE email IS NOT NULL")
	if err != nil {
		return err
	}
	for rows.Next() {
		var id, email string
		if err := rows.Scan(&id, &email); err != nil {
			rows.Close()
			return err
		}
		users[email] = id
	}
	rows.Close()

	// Parents first, so every folder exists before its children.
	ordered := orderByDepth(m.Files)
	var imported, skipped int
	var bytes int64
	for i, f := range ordered {
		var exists bool
		if err := s.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM files WHERE id=?)", f.ID).Scan(&exists); err != nil {
			return err
		}
		if exists {
			skipped++
			continue
		}
		blob := ""
		if !f.Folder && f.Size > 0 {
			src := filepath.Join(dir, "blobs", f.ID)
			if err := verifyFile(src, f.Size, f.SHA256); err != nil {
				return fmt.Errorf("%s: %w", f.ID, err)
			}
			if err := checkCiphertextFile(src, f.Size); err != nil {
				return fmt.Errorf("%s: invalid ciphertext: %w", f.ID, err)
			}
			if blob, err = s.adoptBlob(src, false); err != nil {
				return fmt.Errorf("%s: move into storage (import dir must be on the data volume): %w", f.ID, err)
			}
		}
		if err := s.importRow(ctx, f, blob, users[strings.ToLower(f.Owner)]); err != nil {
			if blob != "" {
				_ = os.Rename(s.blobPath(blob), filepath.Join(dir, "blobs", f.ID))
			}
			return fmt.Errorf("%s: %w", f.ID, err)
		}
		imported++
		bytes += f.Size
		if (i+1)%500 == 0 {
			fmt.Printf("… %d/%d\n", i+1, len(ordered))
		}
	}
	fmt.Printf("imported %d files (%d bytes), skipped %d already present\n", imported, bytes, skipped)
	return nil
}

func (s *server) importRow(ctx context.Context, f importFile, blob, ownerID string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var parent, blobArg, owner any
	if f.Parent != "" {
		parent = f.Parent
	}
	if blob != "" {
		blobArg = blob
	}
	if ownerID != "" {
		owner = ownerID
	}
	if _, err = tx.ExecContext(ctx,
		`INSERT INTO files(id,parent,folder,name_tag,meta,size,blob,version,created,modified,owner_id)
		 VALUES(?,?,?,?,?,?,?,1,?,?,?)`,
		f.ID, parent, f.Folder, f.NameTag, f.Meta, f.Size, blobArg, f.Created, f.Modified, owner); err != nil {
		return err
	}
	if err = recordChange(ctx, tx, f.ID, false, f.Parent); err != nil {
		return err
	}
	return tx.Commit()
}

func validateImport(m importManifest) error {
	ids := map[string]importFile{}
	for _, f := range m.Files {
		switch {
		case !fileIDRE.MatchString(f.ID):
			return fmt.Errorf("invalid id %q", f.ID)
		case f.Parent != "" && !fileIDRE.MatchString(f.Parent):
			return fmt.Errorf("%s: invalid parent", f.ID)
		case !tagRE.MatchString(f.NameTag) || !validMeta(f.Meta):
			return fmt.Errorf("%s: invalid name tag or meta", f.ID)
		case f.Folder && f.Size != 0:
			return fmt.Errorf("%s: folder with content", f.ID)
		case !f.Folder && f.Size > 0 && !hexRE.MatchString(f.SHA256):
			return fmt.Errorf("%s: missing sha256", f.ID)
		case f.Size < 0 || f.Created <= 0 || f.Modified <= 0:
			return fmt.Errorf("%s: invalid size or time", f.ID)
		}
		if _, dup := ids[f.ID]; dup {
			return fmt.Errorf("duplicate id %s", f.ID)
		}
		ids[f.ID] = f
	}
	for _, f := range m.Files {
		if f.Parent == "" {
			continue
		}
		p, ok := ids[f.Parent]
		if !ok {
			return fmt.Errorf("%s: parent %s not in manifest", f.ID, f.Parent)
		}
		if !p.Folder {
			return fmt.Errorf("%s: parent %s is not a folder", f.ID, f.Parent)
		}
	}
	return nil
}

func orderByDepth(files []importFile) []importFile {
	byID := map[string]importFile{}
	for _, f := range files {
		byID[f.ID] = f
	}
	depth := map[string]int{}
	var d func(id string, seen int) int
	d = func(id string, seen int) int {
		if v, ok := depth[id]; ok {
			return v
		}
		f := byID[id]
		v := 0
		if f.Parent != "" && seen < 256 {
			v = d(f.Parent, seen+1) + 1
		}
		depth[id] = v
		return v
	}
	out := append([]importFile(nil), files...)
	for _, f := range out {
		d(f.ID, 0)
	}
	// stable insertion by depth keeps manifest order within a level
	buckets := map[int][]importFile{}
	maxDepth := 0
	for _, f := range out {
		buckets[depth[f.ID]] = append(buckets[depth[f.ID]], f)
		maxDepth = max(maxDepth, depth[f.ID])
	}
	out = out[:0]
	for i := 0; i <= maxDepth; i++ {
		out = append(out, buckets[i]...)
	}
	return out
}
