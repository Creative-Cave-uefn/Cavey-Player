package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strings"
	"text/tabwriter"
	"time"

	"golang.org/x/crypto/argon2"
)

const (
	accessTTL  = 15 * time.Minute
	refreshTTL = 90 * 24 * time.Hour // sliding: every refresh extends it
	pairingTTL = 10 * time.Minute
)

type user struct {
	ID       string `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email,omitempty"`
	Name     string `json:"name,omitempty"`
	Role     string `json:"role"`
}

type tokens struct {
	Access  string `json:"accessToken"`
	Refresh string `json:"refreshToken"`
	Expires int    `json:"expiresIn"`
	User    user   `json:"user"`
}

var (
	loginRE = regexp.MustCompile(`^[a-z0-9_.-]{3,48}$`)
	emailRE = regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`)
	hexRE   = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

func digest(v string) []byte { h := sha256.Sum256([]byte(v)); return h[:] }

func tokenOK(v string) bool { return hexRE.MatchString(v) }

// ---- passwords (Argon2id) ----

func passwordHash(p string) string {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		panic(err)
	}
	h := argon2.IDKey([]byte(p), salt, 3, 64*1024, 2, 32)
	return "v1$" + base64.RawStdEncoding.EncodeToString(salt) + "$" + base64.RawStdEncoding.EncodeToString(h)
}

// dummyHash keeps unknown accounts on the same costly path as real ones.
var dummyHash = passwordHash("cavey-timing-equaliser")

func verifyPassword(p, stored string) bool {
	parts := strings.Split(stored, "$")
	if len(parts) != 3 || parts[0] != "v1" {
		return false
	}
	salt, e1 := base64.RawStdEncoding.DecodeString(parts[1])
	want, e2 := base64.RawStdEncoding.DecodeString(parts[2])
	if e1 != nil || e2 != nil || len(salt) != 16 || len(want) != 32 {
		return false
	}
	got := argon2.IDKey([]byte(p), salt, 3, 64*1024, 2, 32)
	return subtle.ConstantTimeCompare(got, want) == 1
}

func validPassword(p string) bool { return len(p) >= 12 && len(p) <= 256 }

// ---- rate limiting ----

// allow permits at most max attempts per key per minute.
func (s *server) allow(key string, max int) bool {
	s.limitMu.Lock()
	defer s.limitMu.Unlock()
	now := time.Now()
	if len(s.limits) > 8192 {
		for k, a := range s.limits {
			if now.After(a.until) {
				delete(s.limits, k)
			}
		}
		if len(s.limits) > 8192 {
			return false
		}
	}
	a := s.limits[key]
	if now.After(a.until) {
		a = attempt{until: now.Add(time.Minute)}
	}
	a.count++
	s.limits[key] = a
	return a.count <= max
}

// ---- sessions ----

func (s *server) issue(ctx context.Context, u user, method string) (tokens, error) {
	t := tokens{Access: randomHex(32), Refresh: randomHex(32), Expires: int(accessTTL.Seconds()), User: u}
	now := time.Now()
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO sessions(id,user_id,access_hash,refresh_hash,access_until,refresh_until,method,created)
		 SELECT ?,id,?,?,?,?,?,? FROM users WHERE id=? AND NOT disabled`,
		randomHex(16), digest(t.Access), digest(t.Refresh), now.Add(accessTTL).Unix(), now.Add(refreshTTL).Unix(),
		method, now.Unix(), u.ID)
	return t, err
}

func scanUser(row interface{ Scan(...any) error }) (user, string, bool, error) {
	var u user
	var hash sql.NullString
	var disabled bool
	err := row.Scan(&u.ID, &u.Username, &u.Email, &u.Name, &u.Role, &hash, &disabled)
	return u, hash.String, disabled, err
}

const userColumns = "id,username,coalesce(email,''),display_name,role,password_hash,disabled"

func (s *server) login(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Identifier string `json:"identifier"`
		Password   string `json:"password"`
	}
	if !readJSON(w, r, 4096, &b) {
		return
	}
	id := strings.ToLower(strings.TrimSpace(b.Identifier))
	if id == "" || len(id) > 254 || len(b.Password) > 256 {
		problem(w, 401, "invalid_credentials")
		return
	}
	if !s.allow("login-user:"+id, 10) || !s.allow("login-ip:"+s.clientIP(r), 20) {
		problem(w, 429, "rate_limited")
		return
	}
	select {
	case s.authSlots <- struct{}{}:
		defer func() { <-s.authSlots }()
	default:
		problem(w, 429, "rate_limited")
		return
	}
	u, hash, disabled, err := scanUser(s.db.QueryRowContext(r.Context(),
		"SELECT "+userColumns+" FROM users WHERE username=?1 OR email=?1", id))
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		fail(w, err)
		return
	}
	stored := hash
	if stored == "" {
		stored = dummyHash
	}
	ok := verifyPassword(b.Password, stored)
	if err != nil || hash == "" || !ok || disabled {
		problem(w, 401, "invalid_credentials")
		return
	}
	// The INSERT re-checks "not disabled"; a password change deletes sessions.
	t, err := s.issue(r.Context(), u, "password")
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, t)
}

func (s *server) loginGoogle(w http.ResponseWriter, r *http.Request) {
	var b struct {
		IDToken string `json:"idToken"`
		Invite  string `json:"invite"`
	}
	if !readJSON(w, r, 16<<10, &b) {
		return
	}
	if !s.allow("google-ip:"+s.clientIP(r), 30) {
		problem(w, 429, "rate_limited")
		return
	}
	if !s.google.enabled() {
		problem(w, 501, "google_disabled")
		return
	}
	email, err := s.google.verify(r.Context(), b.IDToken)
	if err != nil {
		problem(w, 401, "invalid_google_token")
		return
	}
	u, _, disabled, err := scanUser(s.db.QueryRowContext(r.Context(),
		"SELECT "+userColumns+" FROM users WHERE email=?", email))
	if errors.Is(err, sql.ErrNoRows) && b.Invite != "" {
		// Registration only through an invite link; the email is verified by Google.
		u, err = s.registerGoogle(r.Context(), b.Invite, email)
		if errors.Is(err, errInvite) {
			problem(w, 403, "invalid_invite")
			return
		}
		disabled = false
	}
	if errors.Is(err, sql.ErrNoRows) || (err == nil && disabled) {
		// No self-registration without an invite: the admin creates accounts with known emails.
		problem(w, 403, "account_not_found")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	t, err := s.issue(r.Context(), u, "google")
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, t)
}

// createPairing gives a signed-in device a one-time code for a QR. The QR also
// carries the library key, which never reaches the server.
func (s *server) createPairing(w http.ResponseWriter, r *http.Request, u user) {
	if !s.allow("pair-new:"+u.ID, 10) {
		problem(w, 429, "rate_limited")
		return
	}
	code := randomHex(32)
	if _, err := s.db.ExecContext(r.Context(), "INSERT INTO pairings(code_hash,user_id,expires) VALUES(?,?,?)",
		digest(code), u.ID, time.Now().Add(pairingTTL).Unix()); err != nil {
		fail(w, err)
		return
	}
	reply(w, 201, map[string]any{"code": code, "expiresIn": int(pairingTTL.Seconds())})
}

func (s *server) loginPairing(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Code string `json:"code"`
	}
	if !readJSON(w, r, 4096, &b) {
		return
	}
	if !s.allow("pair-ip:"+s.clientIP(r), 20) {
		problem(w, 429, "rate_limited")
		return
	}
	if !tokenOK(b.Code) {
		problem(w, 401, "invalid_pairing")
		return
	}
	var uid string
	// Single use: the row is consumed whether or not the session insert works.
	err := s.db.QueryRowContext(r.Context(),
		"DELETE FROM pairings WHERE code_hash=? AND expires>? RETURNING user_id", digest(b.Code), time.Now().Unix()).Scan(&uid)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 401, "invalid_pairing")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	u, _, disabled, err := scanUser(s.db.QueryRowContext(r.Context(), "SELECT "+userColumns+" FROM users WHERE id=?", uid))
	if err != nil || disabled {
		problem(w, 401, "invalid_pairing")
		return
	}
	t, err := s.issue(r.Context(), u, "pairing")
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, t)
}

func (s *server) refresh(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Refresh string `json:"refreshToken"`
	}
	if !readJSON(w, r, 4096, &b) {
		return
	}
	if !tokenOK(b.Refresh) {
		problem(w, 401, "invalid_session")
		return
	}
	t := tokens{Access: randomHex(32), Refresh: randomHex(32), Expires: int(accessTTL.Seconds())}
	now := time.Now()
	var uid string
	err := s.db.QueryRowContext(r.Context(),
		`UPDATE sessions SET access_hash=?, refresh_hash=?, access_until=?, refresh_until=?
		 WHERE refresh_hash=? AND refresh_until>? AND user_id IN (SELECT id FROM users WHERE NOT disabled)
		 RETURNING user_id`,
		digest(t.Access), digest(t.Refresh), now.Add(accessTTL).Unix(), now.Add(refreshTTL).Unix(),
		digest(b.Refresh), now.Unix()).Scan(&uid)
	if errors.Is(err, sql.ErrNoRows) {
		problem(w, 401, "invalid_session")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	if t.User, _, _, err = scanUser(s.db.QueryRowContext(r.Context(), "SELECT "+userColumns+" FROM users WHERE id=?", uid)); err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, t)
}

func (s *server) logout(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Refresh string `json:"refreshToken"`
	}
	if !readJSON(w, r, 4096, &b) {
		return
	}
	a := bearer(r)
	if tokenOK(a) || tokenOK(b.Refresh) {
		if _, err := s.db.ExecContext(r.Context(), "DELETE FROM sessions WHERE access_hash=? OR refresh_hash=?",
			digest(a), digest(b.Refresh)); err != nil {
			fail(w, err)
			return
		}
	}
	w.WriteHeader(204)
}

func bearer(r *http.Request) string {
	v := r.Header.Get("Authorization")
	if !strings.HasPrefix(v, "Bearer ") {
		return ""
	}
	return strings.TrimPrefix(v, "Bearer ")
}

// auth wraps handlers that require a valid access token.
func (s *server) auth(h func(http.ResponseWriter, *http.Request, user)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		t := bearer(r)
		if !tokenOK(t) {
			problem(w, 401, "invalid_session")
			return
		}
		u, _, _, err := scanUser(s.db.QueryRowContext(r.Context(),
			`SELECT u.id,u.username,coalesce(u.email,''),u.display_name,u.role,u.password_hash,u.disabled
			 FROM sessions s JOIN users u ON u.id=s.user_id
			 WHERE s.access_hash=? AND s.access_until>? AND NOT u.disabled`, digest(t), time.Now().Unix()))
		if errors.Is(err, sql.ErrNoRows) {
			problem(w, 401, "invalid_session")
			return
		}
		if err != nil {
			fail(w, err)
			return
		}
		h(w, r, u)
	}
}

func (s *server) me(w http.ResponseWriter, r *http.Request, u user) { reply(w, 200, u) }

// listUsers lets clients show who is in the library (the Drive "members" view).
func (s *server) listUsers(w http.ResponseWriter, r *http.Request, u user) {
	rows, err := s.db.QueryContext(r.Context(),
		"SELECT id,username,coalesce(email,''),display_name,role FROM users WHERE NOT disabled ORDER BY username")
	if err != nil {
		fail(w, err)
		return
	}
	defer rows.Close()
	out := []user{}
	for rows.Next() {
		var x user
		if err := rows.Scan(&x.ID, &x.Username, &x.Email, &x.Name, &x.Role); err != nil {
			fail(w, err)
			return
		}
		out = append(out, x)
	}
	reply(w, 200, map[string]any{"users": out})
}

// ---- admin CLI ----

func readPassword(in io.Reader) (string, error) {
	p, err := bufio.NewReader(io.LimitReader(in, 1024)).ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	p = strings.TrimRight(p, "\r\n")
	if !validPassword(p) {
		return "", errors.New("password must be 12-256 bytes")
	}
	return p, nil
}

// user-create USERNAME EMAIL|- ROLE [--no-password] [--name "Display name"]
// The password comes from stdin unless --no-password (Google/pairing only).
func (s *server) cliCreateUser(ctx context.Context, args []string, in io.Reader) error {
	usage := errors.New(`usage: user-create USERNAME EMAIL|- owner|admin|member [--no-password] [--name NAME]  (password via stdin)`)
	if len(args) < 3 {
		return usage
	}
	name, email, role := strings.ToLower(args[0]), strings.ToLower(args[1]), args[2]
	withPassword, display := true, ""
	for i := 3; i < len(args); i++ {
		switch args[i] {
		case "--no-password":
			withPassword = false
		case "--name":
			if i+1 >= len(args) {
				return usage
			}
			i++
			display = args[i]
		default:
			return usage
		}
	}
	if !loginRE.MatchString(name) || (role != "owner" && role != "admin" && role != "member") {
		return errors.New("invalid username or role")
	}
	var em any
	if email != "-" {
		if len(email) > 254 || !emailRE.MatchString(email) {
			return errors.New("invalid email")
		}
		em = email
	}
	if !withPassword && em == nil {
		return errors.New("an account without password needs an email for Google sign-in")
	}
	var hash any
	if withPassword {
		p, err := readPassword(in)
		if err != nil {
			return err
		}
		hash = passwordHash(p)
	}
	_, err := s.db.ExecContext(ctx,
		"INSERT INTO users(id,username,email,display_name,password_hash,role,created) VALUES(?,?,?,?,?,?,?)",
		randomHex(16), name, em, display, hash, role, time.Now().Unix())
	if err == nil {
		fmt.Printf("created %s\n", name)
	}
	return err
}

func (s *server) cliSetPassword(ctx context.Context, args []string, in io.Reader) error {
	if len(args) != 1 {
		return errors.New("usage: user-password USERNAME  (new password via stdin)")
	}
	p, err := readPassword(in)
	if err != nil {
		return err
	}
	return s.changeUser(ctx, args[0], "UPDATE users SET password_hash=? WHERE username=? RETURNING id", passwordHash(p))
}

func (s *server) cliDisableUser(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("usage: user-disable USERNAME")
	}
	return s.changeUser(ctx, args[0], "UPDATE users SET disabled=1 WHERE username=? RETURNING id")
}

// changeUser applies an update and revokes every session of that user.
func (s *server) changeUser(ctx context.Context, username, query string, args ...any) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var id string
	if err = tx.QueryRowContext(ctx, query, append(args, strings.ToLower(username))...).Scan(&id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return errors.New("no such user")
		}
		return err
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM sessions WHERE user_id=?", id); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM pairings WHERE user_id=?", id); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *server) cliListUsers(ctx context.Context, out io.Writer) error {
	rows, err := s.db.QueryContext(ctx,
		"SELECT username,coalesce(email,'-'),role,password_hash IS NOT NULL,disabled FROM users ORDER BY username")
	if err != nil {
		return err
	}
	defer rows.Close()
	tw := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
	fmt.Fprintln(tw, "USERNAME\tEMAIL\tROLE\tPASSWORD\tDISABLED")
	for rows.Next() {
		var name, email, role string
		var pw, disabled bool
		if err := rows.Scan(&name, &email, &role, &pw, &disabled); err != nil {
			return err
		}
		fmt.Fprintf(tw, "%s\t%s\t%s\t%v\t%v\n", name, email, role, pw, disabled)
	}
	return tw.Flush()
}
