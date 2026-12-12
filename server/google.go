package main

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"math/big"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"
)

// googleVerifier checks Google ID tokens (RS256 JWTs) against Google's
// published keys. Google sign-in only proves identity: no Drive access.
type googleVerifier struct {
	clients []string
	certURL string
	http    *http.Client
	now     func() time.Time

	mu      sync.Mutex
	keys    map[string]*rsa.PublicKey
	expires time.Time
}

func newGoogleVerifier(clients []string) *googleVerifier {
	return &googleVerifier{
		clients: clients,
		certURL: "https://www.googleapis.com/oauth2/v3/certs",
		http:    &http.Client{Timeout: 10 * time.Second},
		now:     time.Now,
	}
}

func (g *googleVerifier) enabled() bool { return len(g.clients) > 0 }

type googleClaims struct {
	Iss           string `json:"iss"`
	Aud           string `json:"aud"`
	Azp           string `json:"azp"`
	Exp           int64  `json:"exp"`
	Iat           int64  `json:"iat"`
	Email         string `json:"email"`
	EmailVerified any    `json:"email_verified"` // bool, or "true" in older tokens
}

func (g *googleVerifier) verify(ctx context.Context, token string) (string, error) {
	parts := strings.Split(token, ".")
	if len(token) > 8192 || len(parts) != 3 {
		return "", errors.New("malformed token")
	}
	var header struct {
		Alg string `json:"alg"`
		Kid string `json:"kid"`
	}
	if err := decodeSegment(parts[0], &header); err != nil || header.Alg != "RS256" || header.Kid == "" {
		return "", errors.New("unsupported token header")
	}
	key, err := g.key(ctx, header.Kid)
	if err != nil {
		return "", err
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return "", errors.New("bad signature encoding")
	}
	sum := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if err := rsa.VerifyPKCS1v15(key, crypto.SHA256, sum[:], sig); err != nil {
		return "", errors.New("bad signature")
	}
	var c googleClaims
	if err := decodeSegment(parts[1], &c); err != nil {
		return "", errors.New("bad claims")
	}
	now := g.now().Unix()
	const skew = 60
	switch {
	case c.Iss != "accounts.google.com" && c.Iss != "https://accounts.google.com":
		return "", errors.New("wrong issuer")
	case !slices.Contains(g.clients, c.Aud) && !slices.Contains(g.clients, c.Azp):
		return "", errors.New("token issued to another app")
	case c.Exp+skew < now || c.Iat-skew > now:
		return "", errors.New("token expired")
	case c.EmailVerified != true && c.EmailVerified != "true":
		return "", errors.New("email not verified")
	case c.Email == "":
		return "", errors.New("no email")
	}
	return strings.ToLower(c.Email), nil
}

func decodeSegment(seg string, v any) error {
	raw, err := base64.RawURLEncoding.DecodeString(seg)
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, v)
}

// key returns Google's signing key by ID, refreshing the cached set when it
// expires or an unknown key ID appears (Google rotates keys).
func (g *googleVerifier) key(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if k, ok := g.keys[kid]; ok && g.now().Before(g.expires) {
		return k, nil
	}
	if err := g.fetch(ctx); err != nil {
		if k, ok := g.keys[kid]; ok { // stale but known: tolerate a Google outage
			return k, nil
		}
		return nil, err
	}
	if k, ok := g.keys[kid]; ok {
		return k, nil
	}
	return nil, errors.New("unknown signing key")
}

func (g *googleVerifier) fetch(ctx context.Context) error {
	req, err := http.NewRequestWithContext(ctx, "GET", g.certURL, nil)
	if err != nil {
		return err
	}
	res, err := g.http.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return errors.New("google certs unavailable")
	}
	var set struct {
		Keys []struct {
			Kid, Kty, Alg, N, E string
		} `json:"keys"`
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&set); err != nil {
		return err
	}
	keys := map[string]*rsa.PublicKey{}
	for _, k := range set.Keys {
		if k.Kty != "RSA" {
			continue
		}
		n, e1 := base64.RawURLEncoding.DecodeString(k.N)
		e, e2 := base64.RawURLEncoding.DecodeString(k.E)
		if e1 != nil || e2 != nil || len(e) > 4 {
			continue
		}
		exp := 0
		for _, b := range e {
			exp = exp<<8 | int(b)
		}
		keys[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: exp}
	}
	if len(keys) == 0 {
		return errors.New("no google keys")
	}
	g.keys = keys
	g.expires = g.now().Add(maxAge(res.Header.Get("Cache-Control")))
	return nil
}

func maxAge(cc string) time.Duration {
	for _, part := range strings.Split(cc, ",") {
		part = strings.TrimSpace(part)
		if v, ok := strings.CutPrefix(part, "max-age="); ok {
			if d, err := time.ParseDuration(v + "s"); err == nil && d > 0 {
				return min(d, 24*time.Hour)
			}
		}
	}
	return time.Hour
}
