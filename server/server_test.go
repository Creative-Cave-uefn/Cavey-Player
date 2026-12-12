package main

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"cavey/server/cryptoformat"
)

// ---- harness ----

type harness struct {
	t   *testing.T
	s   *server
	srv *httptest.Server
}

func newHarness(t *testing.T, mutate func(*config)) *harness {
	t.Helper()
	cfg := config{listen: ":0", dataDir: t.TempDir(), maxFileBytes: 64 << 20}
	if mutate != nil {
		mutate(&cfg)
	}
	s, err := openServer(cfg)
	if err != nil {
		t.Fatal(err)
	}
	h := &harness{t: t, s: s, srv: httptest.NewServer(s.routes())}
	t.Cleanup(func() { h.srv.Close(); s.close() })
	return h
}

func (h *harness) user(name, email, role, password string) {
	h.t.Helper()
	args := []string{name, email, role}
	in := password + "\n"
	if password == "" {
		args = append(args, "--no-password")
		in = ""
	}
	if err := h.s.cliCreateUser(context.Background(), args, strings.NewReader(in)); err != nil {
		h.t.Fatal(err)
	}
}

type resp struct {
	status int
	header http.Header
	body   []byte
}

func (r resp) json(t *testing.T, v any) {
	t.Helper()
	if err := json.Unmarshal(r.body, v); err != nil {
		t.Fatalf("decode %q: %v", r.body, err)
	}
}

func (h *harness) do(method, path, token string, body any, headers ...string) resp {
	h.t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case []byte:
		rd = bytes.NewReader(b)
	default:
		raw, _ := json.Marshal(b)
		rd = bytes.NewReader(raw)
	}
	req, _ := http.NewRequest(method, h.srv.URL+path, rd)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	for i := 0; i+1 < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		h.t.Fatal(err)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	return resp{res.StatusCode, res.Header, raw}
}

func (h *harness) login(identifier, password string) tokens {
	h.t.Helper()
	r := h.do("POST", "/v1/auth/login", "", map[string]string{"identifier": identifier, "password": password})
	if r.status != 200 {
		h.t.Fatalf("login %s: %d %s", identifier, r.status, r.body)
	}
	var t tokens
	r.json(h.t, &t)
	return t
}

var testRoot = bytes.Repeat([]byte{7}, 32)

func seal(t *testing.T, id string, plain []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	if err := cryptoformat.EncryptV2(&out, bytes.NewReader(plain), int64(len(plain)), testRoot, id); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func tag(s string) string { h := sha256.Sum256([]byte(s)); return hex.EncodeToString(h[:16]) }

func meta(s string) string { return base64.StdEncoding.EncodeToString([]byte("enc:" + s)) }

func sum(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }

// ---- auth ----

func TestPasswordLoginRefreshLogout(t *testing.T) {
	h := newHarness(t, nil)
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")

	if r := h.do("POST", "/v1/auth/login", "", map[string]string{"identifier": "ilya", "password": "wrong password!!"}); r.status != 401 {
		t.Fatalf("wrong password: %d", r.status)
	}
	if r := h.do("POST", "/v1/auth/login", "", map[string]string{"identifier": "nobody", "password": "whatever12345"}); r.status != 401 {
		t.Fatalf("unknown user: %d", r.status)
	}
	tk := h.login("ILYA@example.com", "correct horse battery") // email works, case-insensitive
	if r := h.do("GET", "/v1/me", tk.Access, nil); r.status != 200 || !strings.Contains(string(r.body), `"username":"ilya"`) {
		t.Fatalf("me: %d %s", r.status, r.body)
	}
	if r := h.do("GET", "/v1/me", "", nil); r.status != 401 {
		t.Fatalf("no token: %d", r.status)
	}

	r := h.do("POST", "/v1/auth/refresh", "", map[string]string{"refreshToken": tk.Refresh})
	var next tokens
	r.json(t, &next)
	if r.status != 200 || next.Access == tk.Access {
		t.Fatalf("refresh: %d", r.status)
	}
	// rotation: the old refresh token and old access token are dead
	if r := h.do("POST", "/v1/auth/refresh", "", map[string]string{"refreshToken": tk.Refresh}); r.status != 401 {
		t.Fatalf("reused refresh: %d", r.status)
	}
	if r := h.do("GET", "/v1/me", tk.Access, nil); r.status != 401 {
		t.Fatalf("old access: %d", r.status)
	}
	if r := h.do("POST", "/v1/auth/logout", next.Access, map[string]string{"refreshToken": next.Refresh}); r.status != 204 {
		t.Fatalf("logout: %d", r.status)
	}
	if r := h.do("GET", "/v1/me", next.Access, nil); r.status != 401 {
		t.Fatalf("after logout: %d", r.status)
	}
}

func TestPasswordChangeRevokesSessionsAndGoogleOnlyAccounts(t *testing.T) {
	h := newHarness(t, nil)
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	h.user("friend", "friend@example.com", "member", "") // Google/pairing only
	tk := h.login("ilya", "correct horse battery")
	if err := h.s.cliSetPassword(context.Background(), []string{"ilya"}, strings.NewReader("another long secret\n")); err != nil {
		t.Fatal(err)
	}
	if r := h.do("GET", "/v1/me", tk.Access, nil); r.status != 401 {
		t.Fatalf("session survived password change: %d", r.status)
	}
	h.login("ilya", "another long secret")
	if r := h.do("POST", "/v1/auth/login", "", map[string]string{"identifier": "friend", "password": "anything at all"}); r.status != 401 {
		t.Fatalf("password login on google-only account: %d", r.status)
	}
	if err := h.s.cliDisableUser(context.Background(), []string{"ilya"}); err != nil {
		t.Fatal(err)
	}
	if r := h.do("POST", "/v1/auth/login", "", map[string]string{"identifier": "ilya", "password": "another long secret"}); r.status != 401 {
		t.Fatalf("disabled login: %d", r.status)
	}
}

func TestPairingIsSingleUse(t *testing.T) {
	h := newHarness(t, nil)
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	tk := h.login("ilya", "correct horse battery")
	r := h.do("POST", "/v1/pairings", tk.Access, nil)
	var p struct{ Code string }
	r.json(t, &p)
	if r.status != 201 || len(p.Code) != 64 {
		t.Fatalf("create pairing: %d %s", r.status, r.body)
	}
	r = h.do("POST", "/v1/auth/pair", "", map[string]string{"code": p.Code})
	var phone tokens
	r.json(t, &phone)
	if r.status != 200 || phone.User.Username != "ilya" {
		t.Fatalf("pair: %d %s", r.status, r.body)
	}
	if r := h.do("POST", "/v1/auth/pair", "", map[string]string{"code": p.Code}); r.status != 401 {
		t.Fatalf("pairing reused: %d", r.status)
	}
	if r := h.do("POST", "/v1/pairings", "", nil); r.status != 401 {
		t.Fatalf("pairing without session: %d", r.status)
	}
}

// fakeGoogle signs ID tokens with a local key and serves it as Google's JWKS.
type fakeGoogle struct {
	key *rsa.PrivateKey
	srv *httptest.Server
}

func newFakeGoogle(t *testing.T) *fakeGoogle {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	g := &fakeGoogle{key: k}
	g.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		e := big.NewInt(int64(k.E)).Bytes()
		w.Header().Set("Cache-Control", "public, max-age=3600")
		_ = json.NewEncoder(w).Encode(map[string]any{"keys": []map[string]string{{
			"kid": "k1", "kty": "RSA", "alg": "RS256",
			"n": base64.RawURLEncoding.EncodeToString(k.N.Bytes()), "e": base64.RawURLEncoding.EncodeToString(e),
		}}})
	}))
	t.Cleanup(g.srv.Close)
	return g
}

func (g *fakeGoogle) token(t *testing.T, claims map[string]any) string {
	enc := func(v any) string { raw, _ := json.Marshal(v); return base64.RawURLEncoding.EncodeToString(raw) }
	head := enc(map[string]string{"alg": "RS256", "kid": "k1", "typ": "JWT"})
	body := enc(claims)
	digest := sha256.Sum256([]byte(head + "." + body))
	sig, err := rsa.SignPKCS1v15(rand.Reader, g.key, crypto.SHA256, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	return head + "." + body + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func TestGoogleLogin(t *testing.T) {
	g := newFakeGoogle(t)
	h := newHarness(t, func(c *config) { c.googleClients = []string{"cavey-desktop", "cavey-android"} })
	h.s.google.certURL = g.srv.URL
	h.user("friend", "friend@example.com", "member", "")
	now := time.Now().Unix()
	claims := func(mod func(map[string]any)) map[string]any {
		c := map[string]any{"iss": "https://accounts.google.com", "aud": "cavey-desktop", "azp": "cavey-desktop",
			"exp": now + 3600, "iat": now, "email": "Friend@Example.com", "email_verified": true}
		if mod != nil {
			mod(c)
		}
		return c
	}
	try := func(tok string) int {
		return h.do("POST", "/v1/auth/google", "", map[string]string{"idToken": tok}).status
	}
	if s := try(g.token(t, claims(nil))); s != 200 {
		t.Fatalf("valid token: %d", s)
	}
	if s := try(g.token(t, claims(func(c map[string]any) { c["aud"], c["azp"] = "other-app", "other-app" }))); s != 401 {
		t.Fatalf("foreign audience: %d", s)
	}
	if s := try(g.token(t, claims(func(c map[string]any) { c["email_verified"] = false }))); s != 401 {
		t.Fatalf("unverified email: %d", s)
	}
	if s := try(g.token(t, claims(func(c map[string]any) { c["exp"] = now - 3600 }))); s != 401 {
		t.Fatalf("expired: %d", s)
	}
	if s := try(g.token(t, claims(func(c map[string]any) { c["iss"] = "https://evil.example" }))); s != 401 {
		t.Fatalf("issuer: %d", s)
	}
	if s := try(g.token(t, claims(func(c map[string]any) { c["email"] = "stranger@example.com" }))); s != 403 {
		t.Fatalf("no account: %d", s)
	}
	tampered := g.token(t, claims(nil))
	parts := strings.Split(tampered, ".")
	other, _ := json.Marshal(claims(func(c map[string]any) { c["email"] = "ilya@example.com" }))
	parts[1] = base64.RawURLEncoding.EncodeToString(other)
	if s := try(strings.Join(parts, ".")); s != 401 {
		t.Fatalf("tampered token: %d", s)
	}
}

func TestInvites(t *testing.T) {
	g := newFakeGoogle(t)
	h := newHarness(t, func(c *config) { c.googleClients = []string{"cavey-desktop"} })
	h.s.google.certURL = g.srv.URL
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	h.user("old", "old.friend@example.com", "member", "") // migrated member: account made beforehand
	h.user("member1", "m1@example.com", "member", "member password!")
	owner := h.login("ilya", "correct horse battery").Access
	member := h.login("member1", "member password!").Access
	now := time.Now().Unix()
	google := func(email, invite string) resp {
		tok := g.token(t, map[string]any{"iss": "https://accounts.google.com", "aud": "cavey-desktop", "azp": "cavey-desktop",
			"exp": now + 3600, "iat": now, "email": email, "email_verified": true})
		return h.do("POST", "/v1/auth/google", "", map[string]string{"idToken": tok, "invite": invite})
	}

	if r := h.do("POST", "/v1/invites", member, inviteSpec{}); r.status != 403 {
		t.Fatalf("member created an invite: %d", r.status)
	}
	var inv invite
	r := h.do("POST", "/v1/invites", owner, inviteSpec{Uses: 2})
	r.json(t, &inv)
	if r.status != 201 || len(inv.Token) != 64 || inv.Role != "member" || inv.UsesLeft != 2 {
		t.Fatalf("create invite: %d %s", r.status, r.body)
	}
	// Without an invite a stranger cannot register; with a bad one neither
	if r := google("new@example.com", ""); r.status != 403 {
		t.Fatalf("self-registration without invite: %d", r.status)
	}
	if r := google("new@example.com", strings.Repeat("ab", 32)); r.status != 403 {
		t.Fatalf("bogus invite: %d", r.status)
	}
	// Existing member signs in through the link without using it up
	var tk tokens
	r = google("Old.Friend@example.com", inv.Token)
	r.json(t, &tk)
	if r.status != 200 || tk.User.Username != "old" {
		t.Fatalf("existing member via invite: %d %s", r.status, r.body)
	}
	// New Google account becomes a member
	r = google("Infiresu.1@gmail.com", inv.Token)
	r.json(t, &tk)
	if r.status != 200 || tk.User.Username != "infiresu.1" || tk.User.Role != "member" || tk.User.Email != "infiresu.1@gmail.com" {
		t.Fatalf("register via google: %d %s", r.status, r.body)
	}
	if r := google("infiresu.1@gmail.com", ""); r.status != 200 {
		t.Fatalf("registered user signs in again without invite: %d", r.status)
	}
	// Login+password registration; username collisions are refused
	if r := h.do("POST", "/v1/auth/register", "", map[string]string{"invite": inv.Token, "username": "old", "password": "long enough password"}); r.status != 409 {
		t.Fatalf("taken username: %d", r.status)
	}
	if r := h.do("POST", "/v1/auth/register", "", map[string]string{"invite": inv.Token, "username": "partizan", "password": "short"}); r.status != 400 {
		t.Fatalf("weak password: %d", r.status)
	}
	if r := h.do("POST", "/v1/auth/register", "", map[string]string{"invite": inv.Token, "username": "partizan", "password": "long enough password", "name": "Just PartizaN"}); r.status != 200 {
		t.Fatalf("register with password: %d %s", r.status, r.body)
	}
	if h.login("partizan", "long enough password").Access == "" {
		t.Fatal("registered password account cannot log in")
	}
	// Two uses spent: the link is used up
	if r := google("third@example.com", inv.Token); r.status != 403 {
		t.Fatalf("used-up invite: %d", r.status)
	}
	// Email-bound invite works only for that email; revoke removes a link
	var bound invite
	h.do("POST", "/v1/invites", owner, inviteSpec{Email: "Only@Example.com"}).json(t, &bound)
	if r := google("someone@example.com", bound.Token); r.status != 403 {
		t.Fatalf("bound invite used by another email: %d", r.status)
	}
	var list struct{ Invites []invite }
	h.do("GET", "/v1/invites", owner, nil).json(t, &list)
	if len(list.Invites) != 1 || list.Invites[0].Token != "" || list.Invites[0].Email != "only@example.com" {
		t.Fatalf("list invites: %+v", list)
	}
	if r := h.do("DELETE", "/v1/invites/"+bound.ID, owner, nil); r.status != 204 {
		t.Fatalf("revoke: %d", r.status)
	}
	if r := google("only@example.com", bound.Token); r.status != 403 {
		t.Fatalf("revoked invite still works: %d", r.status)
	}
	// The page never needs the key and does not echo the token back
	page := h.do("GET", "/i/"+inv.Token, "", nil)
	if page.status != 200 || !strings.Contains(string(page.body), "Cavey") || strings.Contains(string(page.body), inv.Token) {
		t.Fatalf("invite page: %d", page.status)
	}
}

// ---- files ----

func TestFileTreeContentRangeAndChanges(t *testing.T) {
	h := newHarness(t, nil)
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	h.user("friend", "friend@example.com", "member", "friend password!")
	owner := h.login("ilya", "correct horse battery").Access
	friend := h.login("friend", "friend password!").Access

	var start struct{ Cursor string }
	h.do("GET", "/v1/changes/start", owner, nil).json(t, &start)

	var root fileJSON
	r := h.do("POST", "/v1/files", owner, createSpec{Folder: true, NameTag: tag("Cave Player"), Meta: meta("Cave Player")})
	r.json(t, &root)
	if r.status != 201 || !root.Folder {
		t.Fatalf("create folder: %d %s", r.status, r.body)
	}

	// The client picks the ID: content and meta are encrypted bound to it.
	libID := "cLibraryJson0001"
	plain := []byte(`{"v":1,"tracks":{}}`)
	var lib fileJSON
	spec := createSpec{ID: libID, Parent: root.ID, NameTag: tag("library.json"), Meta: meta("library.json"),
		Content: base64.StdEncoding.EncodeToString(seal(t, libID, plain))}
	r = h.do("POST", "/v1/files", owner, spec)
	r.json(t, &lib)
	if r.status != 201 || lib.ID != libID || lib.Version != 1 || lib.Owner == nil || lib.Owner.Email != "ilya@example.com" {
		t.Fatalf("create file: %d %s", r.status, r.body)
	}
	if r := h.do("POST", "/v1/files", owner, spec); r.status != 409 {
		t.Fatalf("duplicate id: %d", r.status)
	}

	// list by parent and search by name tag (findLibraries)
	var list struct{ Files []fileJSON }
	h.do("GET", "/v1/files?parent="+root.ID, friend, nil).json(t, &list)
	if len(list.Files) != 1 || list.Files[0].ID != lib.ID {
		t.Fatalf("children: %+v", list.Files)
	}
	h.do("GET", "/v1/files?nameTag="+tag("library.json")+"&order=modified_desc", friend, nil).json(t, &list)
	if len(list.Files) != 1 {
		t.Fatalf("search: %+v", list.Files)
	}
	h.do("GET", "/v1/files?parent="+root.ID+"&nameTag="+tag("nothing"), friend, nil).json(t, &list)
	if len(list.Files) != 0 {
		t.Fatalf("name filter: %+v", list.Files)
	}

	// friend (a member) can write shared files, like a Drive editor
	newer := seal(t, libID, []byte(`{"v":1,"tracks":{"a":{}}}`))
	r = h.do("PUT", "/v1/files/"+lib.ID+"/content", friend, newer)
	var upd fileJSON
	r.json(t, &upd)
	if r.status != 200 || upd.Version != 2 || upd.Size != int64(len(newer)) {
		t.Fatalf("write content: %d %s", r.status, r.body)
	}
	if r := h.do("PUT", "/v1/files/"+lib.ID+"/content", friend, []byte("plaintext is refused")); r.status != 422 {
		t.Fatalf("plaintext accepted: %d", r.status)
	}

	// full read and a Range read
	r = h.do("GET", "/v1/files/"+lib.ID+"/content", friend, nil)
	if r.status != 200 || !bytes.Equal(r.body, newer) || r.header.Get("X-Cavey-Version") != "2" {
		t.Fatalf("read: %d", r.status)
	}
	r = h.do("GET", "/v1/files/"+lib.ID+"/content", friend, nil, "Range", "bytes=0-35")
	if r.status != 206 || !bytes.Equal(r.body, newer[:36]) {
		t.Fatalf("range: %d %d", r.status, len(r.body))
	}

	// members cannot trash the owner's file; the owner can
	if r := h.do("PATCH", "/v1/files/"+lib.ID, friend, map[string]any{"trashed": true}); r.status != 403 {
		t.Fatalf("member trash: %d", r.status)
	}
	var got fileJSON
	h.do("GET", "/v1/files/"+lib.ID, friend, nil).json(t, &got)
	if got.CanTrash {
		t.Fatal("member sees canTrash")
	}
	if r := h.do("PATCH", "/v1/files/"+lib.ID, owner, map[string]any{"trashed": true, "meta": meta("renamed")}); r.status != 200 {
		t.Fatalf("owner trash: %d %s", r.status, r.body)
	}
	h.do("GET", "/v1/files?parent="+root.ID, friend, nil).json(t, &list)
	if len(list.Files) != 0 {
		t.Fatal("trashed file still listed")
	}
	if r := h.do("DELETE", "/v1/files/"+root.ID, owner, nil); r.status != 409 {
		t.Fatalf("delete non-empty folder: %d", r.status)
	}
	if r := h.do("DELETE", "/v1/files/"+lib.ID, owner, nil); r.status != 204 {
		t.Fatalf("delete: %d", r.status)
	}

	// change feed saw create, write, trash and delete
	var ch struct {
		Changes []struct {
			FileID  string
			Parents []string
			Removed bool
		}
		Cursor string
	}
	h.do("GET", "/v1/changes?cursor="+start.Cursor, friend, nil).json(t, &ch)
	if len(ch.Changes) != 5 || !ch.Changes[4].Removed || ch.Changes[4].Parents[0] != root.ID {
		t.Fatalf("changes: %+v", ch.Changes)
	}
	h.do("GET", "/v1/changes?cursor="+ch.Cursor, friend, nil).json(t, &ch)
	if len(ch.Changes) != 0 {
		t.Fatalf("changes after cursor: %+v", ch.Changes)
	}
	// the replaced and deleted blobs are gone from disk
	var orphans bytes.Buffer
	if err := h.s.cliVerifyStorage(context.Background(), &orphans); err != nil || !strings.Contains(orphans.String(), "0 orphaned") {
		t.Fatalf("verify: %v %s", err, orphans.String())
	}
}

// ---- uploads ----

func TestResumableUploadIdempotentCompleteAndQuota(t *testing.T) {
	h := newHarness(t, func(c *config) { c.storageLimit = 3 << 20 })
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	tk := h.login("ilya", "correct horse battery").Access
	var root fileJSON
	h.do("POST", "/v1/files", tk, createSpec{Folder: true, NameTag: tag("music"), Meta: meta("music")}).json(t, &root)

	audio := make([]byte, 1<<20+12345)
	_, _ = rand.Read(audio)
	ct := seal(t, "track", audio)
	r := h.do("POST", "/v1/uploads", tk, uploadSpec{Create: &createSpec{Parent: root.ID, NameTag: tag("song.flac"), Meta: meta("song.flac")},
		Size: int64(len(ct)), SHA256: sum(ct)})
	var up struct{ ID string }
	r.json(t, &up)
	if r.status != 201 {
		t.Fatalf("begin: %d %s", r.status, r.body)
	}
	half := len(ct) / 2
	if r := h.do("PATCH", "/v1/uploads/"+up.ID, tk, ct[:half], "Upload-Offset", "0"); r.status != 204 {
		t.Fatalf("chunk 1: %d %s", r.status, r.body)
	}
	if r := h.do("PATCH", "/v1/uploads/"+up.ID, tk, ct[half:], "Upload-Offset", "0"); r.status != 409 || r.header.Get("Upload-Offset") != strconv.Itoa(half) {
		t.Fatalf("stale offset: %d", r.status)
	}
	r = h.do("HEAD", "/v1/uploads/"+up.ID, tk, nil)
	if r.header.Get("Upload-Offset") != strconv.Itoa(half) {
		t.Fatalf("head offset %q", r.header.Get("Upload-Offset"))
	}
	if r := h.do("POST", "/v1/uploads/"+up.ID+"/complete", tk, nil); r.status != 409 {
		t.Fatalf("complete early: %d", r.status)
	}
	if r := h.do("PATCH", "/v1/uploads/"+up.ID, tk, ct[half:], "Upload-Offset", strconv.Itoa(half)); r.status != 204 {
		t.Fatalf("chunk 2: %d", r.status)
	}
	var f1, f2 fileJSON
	h.do("POST", "/v1/uploads/"+up.ID+"/complete", tk, nil).json(t, &f1)
	r = h.do("POST", "/v1/uploads/"+up.ID+"/complete", tk, nil) // lost response, retried
	r.json(t, &f2)
	if r.status != 201 || f1.ID == "" || f1.ID != f2.ID {
		t.Fatalf("idempotent complete: %s vs %s", f1.ID, f2.ID)
	}
	var list struct{ Files []fileJSON }
	h.do("GET", "/v1/files?parent="+root.ID, tk, nil).json(t, &list)
	if len(list.Files) != 1 {
		t.Fatalf("expected one file, got %d", len(list.Files))
	}
	if r := h.do("GET", "/v1/files/"+f1.ID+"/content", tk, nil); !bytes.Equal(r.body, ct) {
		t.Fatal("content differs after upload")
	}

	// a second file of the same size exceeds the 3 MiB quota
	r = h.do("POST", "/v1/uploads", tk, uploadSpec{Create: &createSpec{Parent: root.ID, NameTag: tag("b"), Meta: meta("b")},
		Size: int64(len(ct)) * 2, SHA256: sum(ct)})
	if r.status != 507 {
		t.Fatalf("quota: %d %s", r.status, r.body)
	}
	// replacing content through an upload bumps the version and keeps the ID
	ct2 := seal(t, "track", audio[:1000])
	h.do("POST", "/v1/uploads", tk, uploadSpec{FileID: f1.ID, Size: int64(len(ct2)), SHA256: sum(ct2)}).json(t, &up)
	h.do("PATCH", "/v1/uploads/"+up.ID, tk, ct2, "Upload-Offset", "0")
	var rep fileJSON
	h.do("POST", "/v1/uploads/"+up.ID+"/complete", tk, nil).json(t, &rep)
	if rep.ID != f1.ID || rep.Version != 2 || rep.Size != int64(len(ct2)) {
		t.Fatalf("replace: %+v", rep)
	}
	// corrupted upload is rejected
	h.do("POST", "/v1/uploads", tk, uploadSpec{FileID: f1.ID, Size: int64(len(ct2)), SHA256: sum(ct2)}).json(t, &up)
	bad := append([]byte(nil), ct2...)
	bad[100] ^= 1
	h.do("PATCH", "/v1/uploads/"+up.ID, tk, bad, "Upload-Offset", "0")
	if r := h.do("POST", "/v1/uploads/"+up.ID+"/complete", tk, nil); r.status != 422 {
		t.Fatalf("corrupt upload: %d", r.status)
	}
}

// ---- import ----

func TestImportMovesBlobsAndIsResumable(t *testing.T) {
	h := newHarness(t, nil)
	h.user("ilya", "ilya@example.com", "owner", "correct horse battery")
	dir := filepath.Join(h.s.cfg.dataDir, "incoming")
	if err := os.MkdirAll(filepath.Join(dir, "blobs"), 0o700); err != nil {
		t.Fatal(err)
	}
	track := seal(t, "1AbCdEfGhIjK", []byte("flac bytes"))
	if err := os.WriteFile(filepath.Join(dir, "blobs", "1AbCdEfGhIjK"), track, 0o600); err != nil {
		t.Fatal(err)
	}
	m := importManifest{Version: 1, Files: []importFile{
		// child listed before its parent on purpose
		{ID: "1AbCdEfGhIjK", Parent: "0RootFolder1", NameTag: tag("song.flac"), Meta: meta("song"), Size: int64(len(track)),
			SHA256: sum(track), Created: 1700000000000, Modified: 1700000000001, Owner: "ILYA@example.com"},
		{ID: "0RootFolder1", Folder: true, NameTag: tag("Cave Player"), Meta: meta("Cave Player"), Created: 1, Modified: 2,
			Owner: "gone@example.com"},
	}}
	raw, _ := json.Marshal(m)
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), raw, 0o600); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if err := h.s.cliImport(ctx, []string{dir}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "blobs", "1AbCdEfGhIjK")); !os.IsNotExist(err) {
		t.Fatal("blob was copied instead of moved")
	}
	if err := h.s.cliImport(ctx, []string{dir}); err != nil { // rerun: everything skipped
		t.Fatal(err)
	}
	tk := h.login("ilya", "correct horse battery").Access
	var f fileJSON
	h.do("GET", "/v1/files/1AbCdEfGhIjK", tk, nil).json(t, &f)
	if f.Parents[0] != "0RootFolder1" || f.Owner == nil || f.Owner.Email != "ilya@example.com" || f.Modified != 1700000000001 {
		t.Fatalf("imported file: %+v", f)
	}
	if r := h.do("GET", "/v1/files/1AbCdEfGhIjK/content", tk, nil); !bytes.Equal(r.body, track) {
		t.Fatal("imported content differs")
	}
	var buf bytes.Buffer
	if err := h.s.cliVerifyStorage(ctx, &buf); err != nil {
		t.Fatalf("verify: %v %s", err, buf.String())
	}
	fmt.Fprint(io.Discard, buf.String())
}
