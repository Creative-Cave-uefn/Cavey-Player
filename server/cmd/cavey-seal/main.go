// cavey-seal runs on a trusted machine (never on the VPS). It turns a Google
// Drive export (tools/migration/export_drive.py) into an encrypted import set
// for the Cavey server: OUT/manifest.json + OUT/blobs/<file id>.
//
//	cavey-seal keygen KEYFILE
//	cavey-seal seal   KEYFILE EXPORT_DIR OUT_DIR [--root-name "Cave Player"] [--root-owner EMAIL] [--base OLD_MANIFEST]
//
// --base: catch-up set. Only entries that are new or changed since OLD_MANIFEST
// (a copy of the earlier export's manifest.json) are sealed; changed ones are
// marked replace and the server updates them in place.
//
//	cavey-seal verify KEYFILE EXPORT_DIR OUT_DIR
//	cavey-seal open   KEYFILE FILE_ID CIPHER_FILE OUT_FILE   (decrypt one stored object, e.g. library.json)
//
// The key file holds the 256-bit library key in hex. Keep several offline
// copies: without it nothing on the server can be decrypted.
package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"cavey/server/cryptoformat"
	"cavey/server/vault"
)

const folderMime = "application/vnd.google-apps.folder"

var idRE = regexp.MustCompile(`^[A-Za-z0-9_-]{8,128}$`)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "cavey-seal:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return errors.New("usage: keygen KEYFILE | seal KEYFILE EXPORT OUT [--root-name N] [--root-owner E] | verify KEYFILE EXPORT OUT")
	}
	switch args[0] {
	case "keygen":
		if len(args) != 2 {
			return errors.New("usage: keygen KEYFILE")
		}
		return keygen(args[1])
	case "seal":
		if len(args) < 4 {
			return errors.New("usage: seal KEYFILE EXPORT_DIR OUT_DIR [--root-name NAME] [--root-owner EMAIL]")
		}
		opts := sealOptions{rootName: "Cave Player"}
		for i := 4; i < len(args); i++ {
			if i+1 >= len(args) {
				return errors.New("missing flag value")
			}
			switch args[i] {
			case "--root-name":
				opts.rootName = args[i+1]
			case "--root-owner":
				opts.rootOwner = args[i+1]
			case "--base":
				opts.base = args[i+1]
			case "--consume":
				opts.consume = args[i+1] == "yes"
			default:
				return fmt.Errorf("unknown flag %s", args[i])
			}
			i++
		}
		v, err := loadKey(args[1])
		if err != nil {
			return err
		}
		return seal(v, args[2], args[3], opts)
	case "verify":
		if len(args) != 4 {
			return errors.New("usage: verify KEYFILE EXPORT_DIR OUT_DIR")
		}
		v, err := loadKey(args[1])
		if err != nil {
			return err
		}
		return verify(v, args[2], args[3])
	case "open":
		if len(args) != 5 {
			return errors.New("usage: open KEYFILE FILE_ID CIPHER_FILE OUT_FILE")
		}
		v, err := loadKey(args[1])
		if err != nil {
			return err
		}
		return openObject(v, args[2], args[3], args[4])
	}
	return fmt.Errorf("unknown command %s", args[0])
}

func keygen(path string) error {
	if _, err := os.Stat(path); err == nil {
		return errors.New("key file exists; refusing to overwrite")
	}
	k := make([]byte, 32)
	if _, err := rand.Read(k); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	_, err = fmt.Fprintln(f, hex.EncodeToString(k))
	if err == nil {
		fmt.Println("library key written to", path, "- make offline copies now")
	}
	return err
}

func loadKey(path string) (*vault.Vault, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return vault.FromHex(string(raw))
}

// ---- export format (tools/migration/export_drive.py) ----

type driveMeta struct {
	ID           string            `json:"id"`
	Name         string            `json:"name"`
	MimeType     string            `json:"mimeType"`
	Trashed      bool              `json:"trashed"`
	Parents      []string          `json:"parents"`
	Properties   map[string]string `json:"properties"`
	CreatedTime  string            `json:"createdTime"`
	ModifiedTime string            `json:"modifiedTime"`
	Owners       []struct {
		Email string `json:"emailAddress"`
		Name  string `json:"displayName"`
	} `json:"owners"`
	MD5  string `json:"md5Checksum"`
	Size string `json:"size"`
}

type exportFile struct {
	ID       string    `json:"id"`
	SHA256   string    `json:"sha256"`
	Size     int64     `json:"size"`
	Metadata driveMeta `json:"metadata"`
}

type exportManifest struct {
	Complete  bool                 `json:"complete"`
	LibraryID string               `json:"libraryId"`
	Files     []exportFile         `json:"files"`
	Inventory map[string]driveMeta `json:"inventory"`
	Errors    map[string]string    `json:"errors"`
}

// ---- import format (server/importer.go) ----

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
	Owner    string `json:"owner"`
	Replace  bool   `json:"replace,omitempty"`
}

type importManifest struct {
	Version int          `json:"version"`
	Files   []importFile `json:"files"`
	Delta   bool         `json:"delta,omitempty"`
}

type sealOptions struct {
	rootName, rootOwner string
	base                string
	consume             bool // delete each plaintext object once its sealed copy decrypts back to it
}

// changedSince reports whether a Drive item differs from the earlier export.
func changedSince(d driveMeta, sha string, old driveMeta, oldSHA string) bool {
	if sha != oldSHA || d.Name != old.Name || d.MimeType != old.MimeType || d.Trashed != old.Trashed {
		return true
	}
	if len(d.Parents) != len(old.Parents) || (len(d.Parents) > 0 && d.Parents[0] != old.Parents[0]) {
		return true
	}
	if len(d.Properties) != len(old.Properties) {
		return true
	}
	for k, v := range d.Properties {
		if old.Properties[k] != v {
			return true
		}
	}
	return false
}

func millis(iso string) int64 {
	t, err := time.Parse(time.RFC3339Nano, iso)
	if err != nil {
		return 0
	}
	return t.UnixMilli()
}

func readExport(dir string) (exportManifest, error) {
	var m exportManifest
	raw, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		return m, err
	}
	if err := json.Unmarshal(raw, &m); err != nil {
		return m, err
	}
	if !m.Complete || len(m.Errors) > 0 {
		return m, fmt.Errorf("export is not complete (%d errors); rerun export_drive.py until complete=true", len(m.Errors))
	}
	return m, nil
}

func seal(v *vault.Vault, exportDir, outDir string, opts sealOptions) error {
	m, err := readExport(exportDir)
	if err != nil {
		return err
	}
	if _, err := os.Stat(outDir); err == nil {
		return errors.New("output directory exists; use a new one")
	}
	if err := os.MkdirAll(filepath.Join(outDir, "blobs"), 0o700); err != nil {
		return err
	}

	// Everything Drive listed, plus exported files that may sit outside the walk.
	all := map[string]driveMeta{}
	for id, d := range m.Inventory {
		all[id] = d
	}
	exported := map[string]exportFile{}
	for _, f := range m.Files {
		exported[f.ID] = f
		if _, ok := all[f.ID]; !ok {
			all[f.ID] = f.Metadata
		}
	}

	// Catch-up set: what the earlier export already had
	var base *exportManifest
	baseSHA := map[string]string{}
	if opts.base != "" {
		raw, err := os.ReadFile(opts.base)
		if err != nil {
			return err
		}
		base = &exportManifest{}
		if err := json.Unmarshal(raw, base); err != nil {
			return fmt.Errorf("base manifest: %w", err)
		}
		for _, f := range base.Files {
			baseSHA[f.ID] = f.SHA256
		}
	}
	var unchanged int

	var out []importFile
	var skipped []string
	referenced := map[string]bool{}
	var earliest int64
	for id, d := range all {
		if !idRE.MatchString(id) {
			return fmt.Errorf("unexpected Drive ID %q", id)
		}
		folder := d.MimeType == folderMime
		replace := false
		if base != nil {
			old, had := base.Inventory[id]
			if !had {
				for _, bf := range base.Files {
					if bf.ID == id {
						old, had = bf.Metadata, true
						break
					}
				}
			}
			if had {
				if !changedSince(d, exported[id].SHA256, old, baseSHA[id]) {
					unchanged++
					continue
				}
				replace = !old.Trashed
			}
		}
		if d.Trashed || (!folder && strings.HasPrefix(d.MimeType, "application/vnd.google-apps.")) {
			skipped = append(skipped, fmt.Sprintf("%s (%s, %s)", id, d.Name, d.MimeType))
			continue
		}
		parent := ""
		if len(d.Parents) > 0 {
			parent = d.Parents[0]
			referenced[parent] = true
		}
		meta := map[string]any{"name": d.Name, "mimeType": d.MimeType, "createdTime": d.CreatedTime}
		owner := ""
		if len(d.Owners) > 0 {
			owner = strings.ToLower(d.Owners[0].Email)
			meta["owner"] = map[string]string{"email": owner, "name": d.Owners[0].Name}
		}
		if len(d.Properties) > 0 {
			meta["properties"] = d.Properties
		}
		f := importFile{ID: id, Parent: parent, Folder: folder, NameTag: v.NameTag(d.Name),
			Created: millis(d.CreatedTime), Modified: millis(d.ModifiedTime), Owner: owner, Replace: replace}
		if !folder {
			e, ok := exported[id]
			switch {
			case ok && e.Size > 0:
				meta["size"] = e.Size
				if d.MD5 != "" {
					meta["md5"] = d.MD5
				}
				if f.SHA256, f.Size, err = sealBlob(v, filepath.Join(exportDir, "objects", id), filepath.Join(outDir, "blobs", id), id, e, opts.consume); err != nil {
					return fmt.Errorf("%s: %w", id, err)
				}
			case (ok && e.Size == 0) || d.Size == "0":
				meta["size"] = 0 // empty Drive file: metadata only
			default:
				return fmt.Errorf("%s (%s) is listed but was not exported", id, d.Name)
			}
		}
		if f.Meta, err = v.SealMeta(id, meta); err != nil {
			return err
		}
		if f.Created == 0 || f.Modified == 0 {
			return fmt.Errorf("%s: missing Drive timestamps", id)
		}
		if earliest == 0 || f.Created < earliest {
			earliest = f.Created
		}
		out = append(out, f)
	}

	// Folders that are referenced but were walk roots (the shared "Cave Player" folder).
	have := map[string]bool{}
	for _, f := range out {
		have[f.ID] = true
	}
	for id := range referenced {
		if have[id] {
			continue
		}
		if base != nil {
			if _, inBase := base.Inventory[id]; inBase || referencedIn(base, id) {
				continue // already on the server from the first import
			}
		}
		meta, err := v.SealMeta(id, map[string]any{"name": opts.rootName, "mimeType": folderMime,
			"owner": map[string]string{"email": opts.rootOwner}})
		if err != nil {
			return err
		}
		out = append(out, importFile{ID: id, Folder: true, NameTag: v.NameTag(opts.rootName), Meta: meta,
			Created: earliest, Modified: earliest, Owner: strings.ToLower(opts.rootOwner)})
		fmt.Printf("root folder %s named %q\n", id, opts.rootName)
	}

	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	raw, err := json.MarshalIndent(importManifest{Version: 1, Files: out, Delta: base != nil}, "", " ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(outDir, "manifest.json"), raw, 0o600); err != nil {
		return err
	}
	var bytes int64
	for _, f := range out {
		bytes += f.Size
	}
	if base != nil {
		fmt.Printf("catch-up: %d unchanged since the base export\n", unchanged)
	}
	fmt.Printf("sealed %d entries, %d ciphertext bytes; skipped %d (trashed or Google-native)\n", len(out), bytes, len(skipped))
	for _, s := range skipped {
		fmt.Println("  skipped:", s)
	}
	return nil
}

// sealBlob checks the exported plaintext against the export's SHA-256, then
// encrypts it bound to the file ID and returns the ciphertext digest and size.
func sealBlob(v *vault.Vault, src, dst, id string, e exportFile, consume bool) (string, int64, error) {
	in, err := os.Open(src)
	if err != nil {
		return "", 0, err
	}
	defer in.Close()
	h := sha256.New()
	if n, err := io.Copy(h, in); err != nil || n != e.Size || hex.EncodeToString(h.Sum(nil)) != e.SHA256 {
		return "", 0, errors.New("exported file does not match its manifest checksum")
	}
	if _, err := in.Seek(0, io.SeekStart); err != nil {
		return "", 0, err
	}
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return "", 0, err
	}
	sum := sha256.New()
	w := io.MultiWriter(out, sum)
	if err := cryptoformat.EncryptV2(w, in, e.Size, v.Root, id); err != nil {
		out.Close()
		return "", 0, err
	}
	if err := out.Sync(); err != nil {
		out.Close()
		return "", 0, err
	}
	if err := out.Close(); err != nil {
		return "", 0, err
	}
	if consume {
		// Check the sealed copy now, then drop the plaintext so both never fit on disk at once.
		blob, err := os.Open(dst)
		if err != nil {
			return "", 0, err
		}
		h := sha256.New()
		err = cryptoformat.DecryptV2Range(h, blob, cryptoformat.V2StoredSize(e.Size), 0, e.Size, v.Root, id)
		blob.Close()
		if err != nil || hex.EncodeToString(h.Sum(nil)) != e.SHA256 {
			return "", 0, errors.New("sealed copy does not decrypt back to the export")
		}
		in.Close()
		if err := os.Remove(src); err != nil {
			return "", 0, err
		}
	}
	return hex.EncodeToString(sum.Sum(nil)), cryptoformat.V2StoredSize(e.Size), nil
}

// verify decrypts every sealed object and every meta and compares them with the
// original export: SHA-256 of the plaintext, names and sizes.
func verify(v *vault.Vault, exportDir, outDir string) error {
	m, err := readExport(exportDir)
	if err != nil {
		return err
	}
	exported := map[string]exportFile{}
	for _, f := range m.Files {
		exported[f.ID] = f
	}
	raw, err := os.ReadFile(filepath.Join(outDir, "manifest.json"))
	if err != nil {
		return err
	}
	var im importManifest
	if err := json.Unmarshal(raw, &im); err != nil {
		return err
	}
	var checked, blobs int
	for _, f := range im.Files {
		meta, err := v.OpenMeta(f.ID, f.Meta)
		if err != nil {
			return fmt.Errorf("%s: %w", f.ID, err)
		}
		if f.NameTag != v.NameTag(fmt.Sprint(meta["name"])) {
			return fmt.Errorf("%s: name tag does not match name", f.ID)
		}
		checked++
		if f.Folder || f.Size == 0 {
			continue
		}
		e, ok := exported[f.ID]
		if !ok {
			return fmt.Errorf("%s: not in export", f.ID)
		}
		path := filepath.Join(outDir, "blobs", f.ID)
		blob, err := os.Open(path)
		if err != nil {
			return err
		}
		st, _ := blob.Stat()
		if st.Size() != f.Size {
			blob.Close()
			return fmt.Errorf("%s: sealed size differs", f.ID)
		}
		h := sha256.New()
		err = cryptoformat.DecryptV2Range(h, blob, f.Size, 0, e.Size, v.Root, f.ID)
		blob.Close()
		if err != nil {
			return fmt.Errorf("%s: %w", f.ID, err)
		}
		if hex.EncodeToString(h.Sum(nil)) != e.SHA256 {
			return fmt.Errorf("%s: decrypted content differs from export", f.ID)
		}
		blobs++
	}
	fmt.Printf("verified %d entries, %d objects decrypt to the exported bytes\n", checked, blobs)
	return nil
}

// referencedIn reports whether id was a parent in the earlier export (the walk root).
func referencedIn(m *exportManifest, id string) bool {
	for _, d := range m.Inventory {
		if len(d.Parents) > 0 && d.Parents[0] == id {
			return true
		}
	}
	return false
}

// openObject decrypts one stored object (the server's blob) to OUT.
func openObject(v *vault.Vault, id, src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	st, err := in.Stat()
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	raw := make([]byte, cryptoformat.V2HeaderSize)
	if _, err := in.ReadAt(raw, 0); err != nil {
		out.Close()
		return err
	}
	h, err := cryptoformat.ParseV2Header(raw, st.Size())
	if err != nil {
		out.Close()
		return err
	}
	if err := cryptoformat.DecryptV2Range(out, in, st.Size(), 0, h.PlainSize, v.Root, id); err != nil {
		out.Close()
		os.Remove(dst)
		return err
	}
	return out.Close()
}
