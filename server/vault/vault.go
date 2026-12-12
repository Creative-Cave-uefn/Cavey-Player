// Package vault mirrors lib/core/cloud/vps_vault.dart: keys derived from the
// library root, encrypted file metadata and keyed name tags. It is used by
// trusted-machine tools (cavey-seal); the server itself never holds a key.
package vault

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"strings"

	"golang.org/x/crypto/hkdf"
)

const metaVersion = 1

type Vault struct {
	Root    []byte
	metaKey []byte
	tagKey  []byte
}

func derive(root []byte, info string) []byte {
	out := make([]byte, 32)
	// nil salt = 32 zero bytes (RFC 5869), same as the Dart client.
	if _, err := io.ReadFull(hkdf.New(sha256.New, root, nil, []byte(info)), out); err != nil {
		panic(err)
	}
	return out
}

func New(root []byte) (*Vault, error) {
	if len(root) != 32 {
		return nil, errors.New("library key must be 32 bytes")
	}
	return &Vault{Root: append([]byte(nil), root...), metaKey: derive(root, "cavey/v2/meta"), tagKey: derive(root, "cavey/v2/name-tag")}, nil
}

func FromHex(s string) (*Vault, error) {
	b, err := hex.DecodeString(strings.TrimSpace(s))
	if err != nil {
		return nil, errors.New("library key must be 64 hex characters")
	}
	return New(b)
}

// NameTag is HMAC-SHA256(tagKey, name), first 16 bytes, hex.
func (v *Vault) NameTag(name string) string {
	m := hmac.New(sha256.New, v.tagKey)
	m.Write([]byte(name))
	return hex.EncodeToString(m.Sum(nil)[:16])
}

func aad(id string) []byte { return []byte("cavey/meta/v1/" + id) }

// SealMeta encrypts metadata bound to the file ID:
// base64(version ‖ nonce(12) ‖ ciphertext ‖ tag(16)).
func (v *Vault) SealMeta(id string, meta map[string]any) (string, error) {
	plain, err := json.Marshal(meta)
	if err != nil {
		return "", err
	}
	block, _ := aes.NewCipher(v.metaKey)
	gcm, _ := cipher.NewGCM(block)
	nonce := make([]byte, 12)
	if _, err := rand.Read(nonce); err != nil {
		return "", err
	}
	out := append([]byte{metaVersion}, nonce...)
	out = gcm.Seal(out, nonce, plain, aad(id))
	return base64.StdEncoding.EncodeToString(out), nil
}

func (v *Vault) OpenMeta(id, sealed string) (map[string]any, error) {
	raw, err := base64.StdEncoding.DecodeString(sealed)
	if err != nil || len(raw) < 1+12+16 || raw[0] != metaVersion {
		return nil, errors.New("unknown meta format")
	}
	block, _ := aes.NewCipher(v.metaKey)
	gcm, _ := cipher.NewGCM(block)
	plain, err := gcm.Open(nil, raw[1:13], raw[13:], aad(id))
	if err != nil {
		return nil, errors.New("meta authentication failed")
	}
	var m map[string]any
	return m, json.Unmarshal(plain, &m)
}
