package vault

import (
	"bytes"
	"testing"
)

// Shared test vector with test/vps_drive_test.dart: Go and Dart must agree
// byte for byte, otherwise migrated files would be unreadable by the app.
const (
	vectorRootByte = 7
	vectorTag      = "6e113fec639897c1f5b5462b5a7c5122"
	vectorMetaID   = "abcdefgh1"
	vectorMeta     = "AdZ2Gx2TlF0eGs+kyM6ejwR3DmXltpvLJOtzFeGxiviLRx4GiUhTCv+oKSZqBerKZeFRCfnMsbloOrgwlNmuBMWVA7Kk6uuuPVOcg3x8U/93XQ=="
)

func vectorVault(t *testing.T) *Vault {
	v, err := New(bytes.Repeat([]byte{vectorRootByte}, 32))
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestNameTagVector(t *testing.T) {
	if got := vectorVault(t).NameTag("library.json"); got != vectorTag {
		t.Fatalf("name tag %s, want %s", got, vectorTag)
	}
}

func TestMetaRoundTripAndBinding(t *testing.T) {
	v := vectorVault(t)
	s, err := v.SealMeta("file-1", map[string]any{"name": "a.flac", "size": 10})
	if err != nil {
		t.Fatal(err)
	}
	m, err := v.OpenMeta("file-1", s)
	if err != nil || m["name"] != "a.flac" {
		t.Fatalf("round trip: %v %v", m, err)
	}
	if _, err := v.OpenMeta("file-2", s); err == nil {
		t.Fatal("meta opened under another file ID")
	}
}

// Meta sealed by the Dart client must open here.
func TestOpenDartMetaVector(t *testing.T) {
	m, err := vectorVault(t).OpenMeta(vectorMetaID, vectorMeta)
	if err != nil || m["name"] != "library.json" {
		t.Fatalf("dart vector: %v %v", m, err)
	}
}
