package main

// Invite links: the only way to register without the admin typing a command.
// The link is https://<server>/i/<token>#k=<library key>. The part after "#"
// never reaches the server, so the server sees the token, not the key.
//
// Existing accounts simply sign in through an invite; a new Google account or
// a new login+password becomes a member and consumes one use.

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"html/template"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
)

const invitesSchema = `
CREATE TABLE IF NOT EXISTS invites (
  token_hash BLOB PRIMARY KEY,
  id         TEXT NOT NULL UNIQUE,
  created_by TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role       TEXT NOT NULL CHECK (role IN ('admin','member')),
  email      TEXT,
  uses_left  INTEGER NOT NULL,
  expires    INTEGER NOT NULL,
  created    INTEGER NOT NULL
);
`

type invite struct {
	ID       string `json:"id"`
	Token    string `json:"token,omitempty"`
	Role     string `json:"role"`
	Email    string `json:"email,omitempty"`
	UsesLeft int    `json:"usesLeft"`
	Expires  int64  `json:"expires"`
	Created  int64  `json:"created"`
}

func isAdmin(u user) bool { return u.Role == "owner" || u.Role == "admin" }

type inviteSpec struct {
	Role  string `json:"role"`
	Email string `json:"email"`
	Uses  int    `json:"uses"`
	Days  int    `json:"days"`
}

func (s *server) newInvite(ctx context.Context, by string, spec inviteSpec) (invite, error) {
	if spec.Role == "" {
		spec.Role = "member"
	}
	if spec.Uses == 0 {
		spec.Uses = 20
	}
	if spec.Days == 0 {
		spec.Days = 14
	}
	spec.Email = strings.ToLower(strings.TrimSpace(spec.Email))
	if (spec.Role != "member" && spec.Role != "admin") || spec.Uses < 1 || spec.Uses > 200 || spec.Days < 1 || spec.Days > 90 ||
		(spec.Email != "" && (len(spec.Email) > 254 || !emailRE.MatchString(spec.Email))) {
		return invite{}, errors.New("invalid invite")
	}
	now := time.Now()
	inv := invite{ID: randomHex(6), Token: randomHex(32), Role: spec.Role, Email: spec.Email, UsesLeft: spec.Uses,
		Expires: now.Add(time.Duration(spec.Days) * 24 * time.Hour).Unix(), Created: now.Unix()}
	var email any
	if spec.Email != "" {
		email = spec.Email
	}
	_, err := s.db.ExecContext(ctx,
		"INSERT INTO invites(token_hash,id,created_by,role,email,uses_left,expires,created) VALUES(?,?,?,?,?,?,?,?)",
		digest(inv.Token), inv.ID, by, inv.Role, email, inv.UsesLeft, inv.Expires, inv.Created)
	return inv, err
}

func (s *server) createInvite(w http.ResponseWriter, r *http.Request, u user) {
	if !isAdmin(u) {
		problem(w, 403, "forbidden")
		return
	}
	var spec inviteSpec
	if !readJSON(w, r, 4096, &spec) {
		return
	}
	if spec.Role == "admin" && u.Role != "owner" {
		problem(w, 403, "forbidden")
		return
	}
	inv, err := s.newInvite(r.Context(), u.ID, spec)
	if err != nil {
		problem(w, 400, "invalid_invite")
		return
	}
	reply(w, 201, inv)
}

func (s *server) listInvites(ctx context.Context) ([]invite, error) {
	rows, err := s.db.QueryContext(ctx,
		"SELECT id,role,coalesce(email,''),uses_left,expires,created FROM invites WHERE uses_left>0 AND expires>? ORDER BY created DESC",
		time.Now().Unix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []invite{}
	for rows.Next() {
		var i invite
		if err := rows.Scan(&i.ID, &i.Role, &i.Email, &i.UsesLeft, &i.Expires, &i.Created); err != nil {
			return nil, err
		}
		out = append(out, i)
	}
	return out, rows.Err()
}

func (s *server) getInvites(w http.ResponseWriter, r *http.Request, u user) {
	if !isAdmin(u) {
		problem(w, 403, "forbidden")
		return
	}
	list, err := s.listInvites(r.Context())
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, map[string]any{"invites": list})
}

func (s *server) revokeInvite(w http.ResponseWriter, r *http.Request, u user) {
	if !isAdmin(u) {
		problem(w, 403, "forbidden")
		return
	}
	res, err := s.db.ExecContext(r.Context(), "DELETE FROM invites WHERE id=?", r.PathValue("id"))
	if err != nil {
		fail(w, err)
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		problem(w, 404, "not_found")
		return
	}
	w.WriteHeader(204)
}

// consumeInvite takes one use inside tx. email is the verified email of the new
// account ("" for login+password accounts).
func consumeInvite(ctx context.Context, tx *sql.Tx, token, email string) (string, error) {
	if !tokenOK(token) {
		return "", errInvite
	}
	var role string
	err := tx.QueryRowContext(ctx,
		`UPDATE invites SET uses_left=uses_left-1
		 WHERE token_hash=? AND uses_left>0 AND expires>? AND (email IS NULL OR email=?)
		 RETURNING role`, digest(token), time.Now().Unix(), email).Scan(&role)
	if errors.Is(err, sql.ErrNoRows) {
		return "", errInvite
	}
	return role, err
}

var errInvite = errors.New("invite invalid, used up or expired")

// usernameFor derives a free login from an email: "Infiresu.1@gmail.com" → "infiresu.1".
func usernameFor(ctx context.Context, tx *sql.Tx, email string) (string, error) {
	base := strings.ToLower(strings.SplitN(email, "@", 2)[0])
	var b strings.Builder
	for _, c := range base {
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-' {
			b.WriteRune(c)
		}
	}
	base = b.String()
	for len(base) < 3 {
		base += "_"
	}
	if len(base) > 40 {
		base = base[:40]
	}
	for i := 0; i < 1000; i++ {
		name := base
		if i > 0 {
			name = base + strconv.Itoa(i+1)
		}
		var n int
		if err := tx.QueryRowContext(ctx, "SELECT count(*) FROM users WHERE username=?", name).Scan(&n); err != nil {
			return "", err
		}
		if n == 0 {
			return name, nil
		}
	}
	return "", errors.New("no free username")
}

// registerGoogle creates a member for a verified Google email through an invite.
func (s *server) registerGoogle(ctx context.Context, token, email string) (user, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return user{}, err
	}
	defer tx.Rollback()
	role, err := consumeInvite(ctx, tx, token, email)
	if err != nil {
		return user{}, err
	}
	name, err := usernameFor(ctx, tx, email)
	if err != nil {
		return user{}, err
	}
	u := user{ID: randomHex(16), Username: name, Email: email, Role: role}
	if _, err := tx.ExecContext(ctx,
		"INSERT INTO users(id,username,email,display_name,password_hash,role,created) VALUES(?,?,?,'',NULL,?,?)",
		u.ID, u.Username, email, role, time.Now().Unix()); err != nil {
		return user{}, err
	}
	return u, tx.Commit()
}

// register creates a login+password member through an invite (for people without Google).
func (s *server) register(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Invite   string `json:"invite"`
		Username string `json:"username"`
		Password string `json:"password"`
		Name     string `json:"name"`
	}
	if !readJSON(w, r, 4096, &b) {
		return
	}
	if !s.allow("register-ip:"+s.clientIP(r), 10) {
		problem(w, 429, "rate_limited")
		return
	}
	name := strings.ToLower(strings.TrimSpace(b.Username))
	if !loginRE.MatchString(name) || strings.Contains(name, "@") {
		problem(w, 400, "invalid_username")
		return
	}
	if !validPassword(b.Password) {
		problem(w, 400, "weak_password")
		return
	}
	display := strings.TrimSpace(b.Name)
	if len(display) > 80 {
		display = display[:80]
	}
	select {
	case s.authSlots <- struct{}{}:
		defer func() { <-s.authSlots }()
	default:
		problem(w, 429, "rate_limited")
		return
	}
	hash := passwordHash(b.Password)
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		fail(w, err)
		return
	}
	defer tx.Rollback()
	var taken int
	if err := tx.QueryRowContext(r.Context(), "SELECT count(*) FROM users WHERE username=?", name).Scan(&taken); err != nil {
		fail(w, err)
		return
	}
	if taken > 0 {
		problem(w, 409, "username_taken")
		return
	}
	role, err := consumeInvite(r.Context(), tx, b.Invite, "")
	if errors.Is(err, errInvite) {
		problem(w, 403, "invalid_invite")
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	u := user{ID: randomHex(16), Username: name, Name: display, Role: role}
	if _, err := tx.ExecContext(r.Context(),
		"INSERT INTO users(id,username,email,display_name,password_hash,role,created) VALUES(?,?,NULL,?,?,?,?)",
		u.ID, name, display, hash, role, time.Now().Unix()); err != nil {
		fail(w, err)
		return
	}
	if err := tx.Commit(); err != nil {
		fail(w, err)
		return
	}
	t, err := s.issue(r.Context(), u, "password")
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, 200, t)
}

// invitePage is what a browser shows for the link. The key stays in the
// fragment; the page only tells people how to use the link in Cavey.
var invitePage = template.Must(template.New("i").Parse(`<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>Приглашение в Cavey</title>
<style>
body{font:16px/1.5 system-ui,sans-serif;background:#141414;color:#eee;max-width:560px;margin:0 auto;padding:40px 20px}
h1{font-size:26px;margin:0 0 12px}ol{padding-left:22px}li{margin:8px 0}
button,a.b{display:inline-block;background:#f5c518;color:#111;border:0;border-radius:10px;padding:12px 18px;font-weight:600;text-decoration:none;cursor:pointer;margin:6px 8px 0 0}
.m{color:#999;font-size:14px}
</style></head><body>
<h1>Вас пригласили в Cavey</h1>
<p>Общая музыкальная библиотека. Музыка хранится на сервере в зашифрованном виде, ключ — в этой ссылке и на ваших устройствах.</p>
<ol>
<li>Установите Cavey: <a href="https://github.com/{{.Repo}}/releases/latest" style="color:#f5c518">Windows и Android</a>.</li>
<li>Откройте Cavey → «По приглашению» и вставьте эту ссылку (или нажмите «Открыть в Cavey»).</li>
<li>Войдите через Google или придумайте логин и пароль.</li>
</ol>
<button id="copy">Скопировать ссылку</button><a class="b" id="open" href="#">Открыть в Cavey</a>
<p class="m" id="state"></p>
<p class="m">Ссылку не пересылайте посторонним: по ней можно войти в библиотеку.</p>
<script>
var link=location.href, ok=/#k=[0-9a-f]{64}$/.test(link);
document.getElementById('state').textContent=ok?'':'В ссылке нет ключа библиотеки — попросите прислать её целиком.';
document.getElementById('open').href='caveyplayer://invite?u='+encodeURIComponent(link);
document.getElementById('copy').onclick=function(){navigator.clipboard.writeText(link).then(function(){document.getElementById('state').textContent='Скопировано';});};
</script></body></html>`))

func (s *server) showInvite(w http.ResponseWriter, r *http.Request) {
	if !tokenOK(r.PathValue("token")) {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'")
	_ = invitePage.Execute(w, map[string]string{"Repo": s.cfg.releasesRepo})
}

// ---- CLI ----

func (s *server) cliCreateInvite(ctx context.Context, args []string, out io.Writer) error {
	spec := inviteSpec{}
	for i := 0; i < len(args); i++ {
		if i+1 >= len(args) {
			return errors.New("usage: invite-create [--role member|admin] [--email E] [--uses N] [--days D]")
		}
		v := args[i+1]
		switch args[i] {
		case "--role":
			spec.Role = v
		case "--email":
			spec.Email = v
		case "--uses":
			spec.Uses, _ = strconv.Atoi(v)
		case "--days":
			spec.Days, _ = strconv.Atoi(v)
		default:
			return fmt.Errorf("unknown flag %s", args[i])
		}
		i++
	}
	var owner string
	if err := s.db.QueryRowContext(ctx, "SELECT id FROM users WHERE role='owner' AND NOT disabled ORDER BY created LIMIT 1").Scan(&owner); err != nil {
		return errors.New("create the owner account first")
	}
	inv, err := s.newInvite(ctx, owner, spec)
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "invite %s (%s, %d uses, until %s)\ntoken %s\nlink: https://<server>/i/%s#k=<library key>\n",
		inv.ID, inv.Role, inv.UsesLeft, time.Unix(inv.Expires, 0).Format("2006-01-02"), inv.Token, inv.Token)
	return nil
}

func (s *server) cliListInvites(ctx context.Context, out io.Writer) error {
	list, err := s.listInvites(ctx)
	if err != nil {
		return err
	}
	fmt.Fprintln(out, "ID            ROLE    USES  UNTIL       EMAIL")
	for _, i := range list {
		fmt.Fprintf(out, "%-13s %-7s %-5d %s  %s\n", i.ID, i.Role, i.UsesLeft, time.Unix(i.Expires, 0).Format("2006-01-02"), i.Email)
	}
	return nil
}

func (s *server) cliRevokeInvite(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("usage: invite-revoke ID")
	}
	res, err := s.db.ExecContext(ctx, "DELETE FROM invites WHERE id=?", args[0])
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return errors.New("no such invite")
	}
	return nil
}
