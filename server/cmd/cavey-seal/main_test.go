package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"cavey/server/cryptoformat"
	"cavey/server/vault"
)

func writeExport(t *testing.T, dir string, files map[string][]byte, inventory map[string]driveMeta) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(dir, "objects"), 0o700); err != nil {
		t.Fatal(err)
	}
	m := exportManifest{Complete: true, LibraryID: "1LibraryJson00", Inventory: inventory, Errors: map[string]string{}}
	for id, b := range files {
		if err := os.WriteFile(filepath.Join(dir, "objects", id), b, 0o600); err != nil {
			t.Fatal(err)
		}
		h := sha256.Sum256(b)
		m.Files = append(m.Files, exportFile{ID: id, SHA256: hex.EncodeToString(h[:]), Size: int64(len(b)), Metadata: inventory[id]})
	}
	raw, _ := json.Marshal(m)
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), raw, 0o600); err != nil {
		t.Fatal(err)
	}
}

func meta(id, name, mime, parent, size string) driveMeta {
	d := driveMeta{ID: id, Name: name, MimeType: mime, Parents: []string{parent}, Size: size,
		CreatedTime: "2025-01-02T03:04:05.000Z", ModifiedTime: "2025-06-07T08:09:10.123Z",
		Properties: map[string]string{"cave_source": "deezer"}}
	d.Owners = append(d.Owners, struct {
		Email string `json:"emailAddress"`
		Name  string `json:"displayName"`
	}{"Friend@Example.com", "Friend"})
	return d
}

func TestSealVerifyRoundTrip(t *testing.T) {
	tmp := t.TempDir()
	keyFile := filepath.Join(tmp, "library.key")
	if err := keygen(keyFile); err != nil {
		t.Fatal(err)
	}
	if err := keygen(keyFile); err == nil {
		t.Fatal("keygen overwrote an existing key")
	}
	v, err := loadKey(keyFile)
	if err != nil {
		t.Fatal(err)
	}
	const hub = "1HubFolder0000"
	song := bytes.Repeat([]byte("flac"), 100000) // crosses 256 KiB records
	inv := map[string]driveMeta{
		"1LibraryJson00": meta("1LibraryJson00", "library.json", "application/json", hub, "17"),
		"1CaveData0000a": meta("1CaveData0000a", "cave-data", folderMime, hub, ""),
		"1SongFile0000a": meta("1SongFile0000a", "Song.mp3", "audio/mpeg", "1CaveData0000a", "400000"),
		"1EmptyFile000a": meta("1EmptyFile000a", "empty.json", "application/json", "1CaveData0000a", "0"),
		"1GoogleDoc000a": meta("1GoogleDoc000a", "notes", "application/vnd.google-apps.document", hub, ""),
	}
	trashed := meta("1TrashedFile0a", "old.mp3", "audio/mpeg", hub, "3")
	trashed.Trashed = true
	inv["1TrashedFile0a"] = trashed
	export := filepath.Join(tmp, "export")
	writeExport(t, export, map[string][]byte{
		"1LibraryJson00": []byte(`{"v":1,"tracks":{}}`), "1SongFile0000a": song, "1EmptyFile000a": {},
	}, inv)

	out := filepath.Join(tmp, "sealed")
	if err := seal(v, export, out, sealOptions{rootName: "Cave Player", rootOwner: "owner@example.com"}); err != nil {
		t.Fatal(err)
	}
	if err := verify(v, export, out); err != nil {
		t.Fatal(err)
	}
	if err := seal(v, export, out, sealOptions{rootName: "x"}); err == nil {
		t.Fatal("seal reused an existing output directory")
	}

	var im importManifest
	raw, _ := os.ReadFile(filepath.Join(out, "manifest.json"))
	if err := json.Unmarshal(raw, &im); err != nil {
		t.Fatal(err)
	}
	byID := map[string]importFile{}
	for _, f := range im.Files {
		byID[f.ID] = f
	}
	if len(im.Files) != 5 { // hub root + library + folder + song + empty; doc and trashed skipped
		t.Fatalf("entries: %d", len(im.Files))
	}
	root := byID[hub]
	if !root.Folder || root.Parent != "" || root.NameTag != v.NameTag("Cave Player") || root.Owner != "owner@example.com" {
		t.Fatalf("root: %+v", root)
	}
	s := byID["1SongFile0000a"]
	if s.Parent != "1CaveData0000a" || s.Size != cryptoformat.V2StoredSize(int64(len(song))) || s.Owner != "friend@example.com" ||
		s.Modified != 1749283750123 {
		t.Fatalf("song: %+v", s)
	}
	m, _ := v.OpenMeta(s.ID, s.Meta)
	if m["name"] != "Song.mp3" || m["mimeType"] != "audio/mpeg" || m["properties"].(map[string]any)["cave_source"] != "deezer" {
		t.Fatalf("song meta: %v", m)
	}
	if e := byID["1EmptyFile000a"]; e.Size != 0 || e.SHA256 != "" {
		t.Fatalf("empty file: %+v", e)
	}
	if _, err := os.Stat(filepath.Join(out, "blobs", "1EmptyFile000a")); !os.IsNotExist(err) {
		t.Fatal("empty file got a blob")
	}
	// plaintext must not appear in the sealed blob
	blob, _ := os.ReadFile(filepath.Join(out, "blobs", s.ID))
	if bytes.Contains(blob, []byte("flacflac")) {
		t.Fatal("sealed blob contains plaintext")
	}
	// a different key cannot verify
	// open: a stored object decrypts back to the song; the wrong ID is rejected
	opened := filepath.Join(tmp, "opened")
	if err := openObject(v, s.ID, filepath.Join(out, "blobs", s.ID), opened); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(opened); !bytes.Equal(got, song) {
		t.Fatal("open: content differs")
	}
	if err := openObject(v, "1OtherFile000a", filepath.Join(out, "blobs", s.ID), filepath.Join(tmp, "x")); err == nil {
		t.Fatal("open with a wrong id must fail")
	}
	other, _ := vault.New(bytes.Repeat([]byte{1}, 32))
	if err := verify(other, export, out); err == nil {
		t.Fatal("verify passed with another key")
	}
	// tampering with an object is detected
	blob[len(blob)-1] ^= 1
	_ = os.WriteFile(filepath.Join(out, "blobs", s.ID), blob, 0o600)
	if err := verify(v, export, out); err == nil || !strings.Contains(err.Error(), s.ID) {
		t.Fatalf("tampering not detected: %v", err)
	}
}

func TestSealRefusesIncompleteExport(t *testing.T) {
	tmp := t.TempDir()
	raw, _ := json.Marshal(exportManifest{Complete: false, Errors: map[string]string{"x": "boom"}})
	_ = os.MkdirAll(filepath.Join(tmp, "export"), 0o700)
	_ = os.WriteFile(filepath.Join(tmp, "export", "manifest.json"), raw, 0o600)
	v, _ := vault.New(bytes.Repeat([]byte{2}, 32))
	if err := seal(v, filepath.Join(tmp, "export"), filepath.Join(tmp, "out"), sealOptions{rootName: "x"}); err == nil {
		t.Fatal("sealed an incomplete export")
	}
}
