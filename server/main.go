// Cavey server: an encrypted file store that stands in for Google Drive.
//
// The server never sees plaintext. Clients encrypt file contents and metadata
// (name, MIME type, checksums, Cavey properties) with a library key that stays
// on devices. The server keeps a Drive-shaped tree of opaque objects: IDs,
// parent folder, a keyed name tag for lookups, ciphertext size, timestamps and
// a version counter.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type config struct {
	listen        string
	dataDir       string
	storageLimit  int64    // logical bytes of ciphertext; 0 = unlimited
	maxFileBytes  int64    // largest single object
	googleClients []string // accepted Google OAuth client IDs (aud/azp)
	trustProxy    bool     // honour X-Forwarded-For from the local reverse proxy
	releasesRepo  string   // GitHub repo with Cavey downloads, shown on invite pages
}

func loadConfig() (config, error) {
	c := config{
		listen:       env("CAVEY_LISTEN", ":8080"),
		dataDir:      env("CAVEY_DATA", "/data"),
		trustProxy:   env("CAVEY_TRUST_PROXY", "true") == "true",
		releasesRepo: env("CAVEY_RELEASES_REPO", "Creative-Cave-uefn/cave-player-releases"),
	}
	var err error
	if c.storageLimit, err = strconv.ParseInt(env("CAVEY_STORAGE_LIMIT_BYTES", "0"), 10, 64); err != nil || c.storageLimit < 0 {
		return c, errors.New("invalid CAVEY_STORAGE_LIMIT_BYTES")
	}
	if c.maxFileBytes, err = strconv.ParseInt(env("CAVEY_MAX_FILE_BYTES", "2147483648"), 10, 64); err != nil || c.maxFileBytes < 1 {
		return c, errors.New("invalid CAVEY_MAX_FILE_BYTES")
	}
	for _, id := range strings.Split(env("CAVEY_GOOGLE_CLIENT_IDS", ""), ",") {
		if id = strings.TrimSpace(id); id != "" {
			c.googleClients = append(c.googleClients, id)
		}
	}
	return c, nil
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "cavey:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	s, err := openServer(cfg)
	if err != nil {
		return err
	}
	defer s.close()

	cmd := "serve"
	if len(args) > 0 {
		cmd, args = args[0], args[1:]
	}
	ctx := context.Background()
	switch cmd {
	case "serve":
		return s.serve()
	case "user-create":
		return s.cliCreateUser(ctx, args, os.Stdin)
	case "user-password":
		return s.cliSetPassword(ctx, args, os.Stdin)
	case "user-disable":
		return s.cliDisableUser(ctx, args)
	case "user-list":
		return s.cliListUsers(ctx, os.Stdout)
	case "invite-create":
		return s.cliCreateInvite(ctx, args, os.Stdout)
	case "invite-list":
		return s.cliListInvites(ctx, os.Stdout)
	case "invite-revoke":
		return s.cliRevokeInvite(ctx, args)
	case "import":
		return s.cliImport(ctx, args)
	case "storage-verify":
		return s.cliVerifyStorage(ctx, os.Stdout)
	case "backup-db":
		return s.cliBackupDB(ctx, args)
	default:
		return fmt.Errorf("unknown command %q (serve, user-create, user-password, user-disable, user-list, invite-create, invite-list, invite-revoke, import, storage-verify, backup-db)", cmd)
	}
}

// cliBackupDB writes a consistent copy of the database while the server runs.
// Blobs are immutable files and can be copied with rsync afterwards.
func (s *server) cliBackupDB(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("usage: backup-db /data/backup/cavey-YYYYMMDD.db")
	}
	if _, err := os.Stat(args[0]); err == nil {
		return errors.New("target exists")
	}
	_, err := s.db.ExecContext(ctx, "VACUUM INTO ?", args[0])
	return err
}

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.healthz)

	mux.HandleFunc("POST /v1/auth/login", s.login)
	mux.HandleFunc("POST /v1/auth/google", s.loginGoogle)
	mux.HandleFunc("POST /v1/auth/pair", s.loginPairing)
	mux.HandleFunc("POST /v1/auth/register", s.register)
	mux.HandleFunc("POST /v1/invites", s.auth(s.createInvite))
	mux.HandleFunc("GET /v1/invites", s.auth(s.getInvites))
	mux.HandleFunc("DELETE /v1/invites/{id}", s.auth(s.revokeInvite))
	mux.HandleFunc("GET /i/{token}", s.showInvite)
	mux.HandleFunc("POST /v1/auth/refresh", s.refresh)
	mux.HandleFunc("POST /v1/auth/logout", s.logout)
	mux.HandleFunc("POST /v1/pairings", s.auth(s.createPairing))
	mux.HandleFunc("GET /v1/me", s.auth(s.me))
	mux.HandleFunc("GET /v1/users", s.auth(s.listUsers))
	mux.HandleFunc("GET /v1/about", s.auth(s.about))

	mux.HandleFunc("GET /v1/files", s.auth(s.listFiles))
	mux.HandleFunc("POST /v1/files", s.auth(s.createFile))
	mux.HandleFunc("GET /v1/files/{id}", s.auth(s.getFile))
	mux.HandleFunc("PATCH /v1/files/{id}", s.auth(s.patchFile))
	mux.HandleFunc("DELETE /v1/files/{id}", s.auth(s.deleteFile))
	mux.HandleFunc("GET /v1/files/{id}/content", s.auth(s.readContent))
	mux.HandleFunc("HEAD /v1/files/{id}/content", s.auth(s.readContent))
	mux.HandleFunc("PUT /v1/files/{id}/content", s.auth(s.writeContent))

	mux.HandleFunc("POST /v1/uploads", s.auth(s.beginUpload))
	mux.HandleFunc("HEAD /v1/uploads/{id}", s.auth(s.uploadStatus))
	mux.HandleFunc("PATCH /v1/uploads/{id}", s.auth(s.patchUpload))
	mux.HandleFunc("DELETE /v1/uploads/{id}", s.auth(s.cancelUpload))
	mux.HandleFunc("POST /v1/uploads/{id}/complete", s.auth(s.finishUpload))

	mux.HandleFunc("GET /v1/changes/start", s.auth(s.changesStart))
	mux.HandleFunc("GET /v1/changes", s.auth(s.listChanges))

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Cache-Control", "private, no-store")
		h.Set("Referrer-Policy", "no-referrer")
		mux.ServeHTTP(w, r)
	})
}

func (s *server) serve() error {
	h := &http.Server{
		Addr:              s.cfg.listen,
		Handler:           s.routes(),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       90 * time.Second,
		MaxHeaderBytes:    32 << 10,
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go s.housekeeping(ctx)
	done := make(chan struct{})
	go func() {
		defer close(done)
		<-ctx.Done()
		c, cancel := context.WithTimeout(context.Background(), 40*time.Second)
		defer cancel()
		if h.Shutdown(c) != nil {
			_ = h.Close()
		}
	}()
	log.Printf("cavey server listening on %s (data %s)", h.Addr, s.cfg.dataDir)
	err := h.ListenAndServe()
	stop()
	<-done
	if err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

// housekeeping drops expired sessions, pairing codes and abandoned uploads.
func (s *server) housekeeping(ctx context.Context) {
	t := time.NewTicker(time.Hour)
	defer t.Stop()
	for {
		s.cleanup(time.Now())
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

func (s *server) healthz(w http.ResponseWriter, r *http.Request) {
	if err := s.db.PingContext(r.Context()); err != nil {
		problem(w, 503, "unavailable")
		return
	}
	reply(w, 200, map[string]bool{"ok": true})
}

// ---- HTTP helpers ----

func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func problem(w http.ResponseWriter, status int, code string) {
	reply(w, status, map[string]string{"error": code})
}

func fail(w http.ResponseWriter, err error) {
	log.Printf("request failed: %v", err)
	problem(w, 500, "internal_error")
}

// readJSON accepts one JSON object of at most limit bytes with no unknown fields.
func readJSON(w http.ResponseWriter, r *http.Request, limit int64, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		problem(w, 400, "invalid_json")
		return false
	}
	if err := d.Decode(new(any)); err != io.EOF {
		problem(w, 400, "invalid_json")
		return false
	}
	return true
}

// clientIP is used only for rate limiting. Behind the host's Caddy the last
// X-Forwarded-For hop is the address Caddy saw.
func (s *server) clientIP(r *http.Request) string {
	if s.cfg.trustProxy {
		parts := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
		if last := strings.TrimSpace(parts[len(parts)-1]); last != "" {
			return last
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}
