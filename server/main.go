package main

import (
 "bufio"
 "context"
 "crypto/rand"
 "crypto/sha256"
 "crypto/subtle"
 _ "embed"
 "encoding/base64"
 "encoding/hex"
 "encoding/json"
 "errors"
 "fmt"
 "io"
 "log"
 "net"
 "net/http"
 "os"
 "os/signal"
 "path/filepath"
 "regexp"
 "strconv"
 "strings"
 "sync"
 "syscall"
 "time"

 "github.com/jackc/pgx/v5"
 "github.com/jackc/pgx/v5/pgxpool"
 "golang.org/x/crypto/argon2"
)

//go:embed schema.sql
var schema string

type server struct {
 db *pgxpool.Pool
 root string
 maxUpload int64
 storageLimit int64
 strictE2EE bool
 authSlots chan struct{}
 limitMu sync.Mutex
 limits map[string]attempt
}
type attempt struct { count int; until time.Time }
type user struct {
 ID string `json:"id"`
 Username string `json:"username"`
 Email string `json:"email,omitempty"`
 Role string `json:"role"`
}
func (u user) identity() string { if u.Email!="" { return u.Email }; return u.Username }
type tokens struct {
 Access string `json:"accessToken"`
 Refresh string `json:"refreshToken"`
 Expires int `json:"expiresIn"`
 User user `json:"user"`
}
var loginRE=regexp.MustCompile("^[a-z0-9_.-]{3,48}$")
var emailRE=regexp.MustCompile("^[^@[:space:]]+@[^@[:space:]]+\\.[^@[:space:]]+$")
var hexRE=regexp.MustCompile("^[0-9a-f]{64}$")
var objectRE=regexp.MustCompile("^[A-Za-z0-9_-]{1,256}$")
var uploadRE=regexp.MustCompile("^[0-9a-f]{32}$")
func random(n int) string { b:=make([]byte,n); if _,e:=rand.Read(b); e!=nil { panic(e) }; return hex.EncodeToString(b) }
func digest(v string) []byte { h:=sha256.Sum256([]byte(v)); return h[:] }
func tokenOK(v string) bool { return len(v)==64 && hexRE.MatchString(v) }
func passwordHash(p string) string {
 salt:=make([]byte,16); if _,e:=rand.Read(salt); e!=nil { panic(e) }
 h:=argon2.IDKey([]byte(p),salt,3,64*1024,2,32)
 return "v1$"+base64.RawStdEncoding.EncodeToString(salt)+"$"+base64.RawStdEncoding.EncodeToString(h)
}
func verifyPassword(p, stored string) bool {
 parts:=strings.Split(stored,"$")
 if len(parts)!=3 || parts[0]!="v1" { return false }
 salt,e:=base64.RawStdEncoding.DecodeString(parts[1]); h,e2:=base64.RawStdEncoding.DecodeString(parts[2])
 if e!=nil || e2!=nil || len(salt)!=16 || len(h)!=32 { return false }
 actual:=argon2.IDKey([]byte(p),salt,3,64*1024,2,32)
 return subtle.ConstantTimeCompare(actual,h)==1
}
func validPassword(p string) bool { return len(p)>=12 && len(p)<=256 }
func env(key,def string) string { if s:=os.Getenv(key); s!="" {return s}; return def }
func main(){
 if e:=run(); e!=nil { log.Fatal(e) }
}
func run() error {
 ctx:=context.Background()
 dsn:=os.Getenv("DATABASE_URL"); if dsn=="" { return errors.New("DATABASE_URL is required") }
 db,e:=pgxpool.New(ctx,dsn); if e!=nil{return e}; defer db.Close()
 if e=db.Ping(ctx);e!=nil{return e}
 s:=&server{db:db,root:env("CAVEY_STORAGE","/data"),authSlots:make(chan struct{},2),limits:map[string]attempt{}}
 mode:=env("CAVEY_E2EE_REQUIRED","false");if mode!="true"&&mode!="false"{return errors.New("CAVEY_E2EE_REQUIRED must be true or false")};s.strictE2EE=mode=="true"
 s.maxUpload,e=strconv.ParseInt(env("CAVEY_MAX_UPLOAD_BYTES","1073741824"),10,64); if e!=nil || s.maxUpload<1 {return errors.New("invalid CAVEY_MAX_UPLOAD_BYTES")}
 s.storageLimit,e=strconv.ParseInt(env("CAVEY_STORAGE_LIMIT_BYTES","0"),10,64);if e!=nil||s.storageLimit<0{return errors.New("invalid CAVEY_STORAGE_LIMIT_BYTES")}
 for _,p:=range []string{"objects","staging"} { if e=os.MkdirAll(filepath.Join(s.root,p),0700);e!=nil{return e} }
 // Serialize schema initialization even when multiple CLI commands start.
 tx,e:=db.Begin(ctx);if e!=nil{return e}; defer tx.Rollback(ctx)
 if _,e=tx.Exec(ctx,"SELECT pg_advisory_xact_lock(69813561)");e!=nil{return e}
 if _,e=tx.Exec(ctx,schema);e!=nil{return e}
 if e=initSecurityMode(ctx,tx,s.strictE2EE);e!=nil{return e};if e=tx.Commit(ctx);e!=nil{return e}
 if len(os.Args)>1 {
  switch os.Args[1] {
  case "user-create": return s.createUser(ctx,os.Args[2:])
  case "user-password": return s.changePassword(ctx,os.Args[2:])
  case "user-disable": if len(os.Args)!=3{return errors.New("usage: user-disable username")}; return s.disableUser(ctx,os.Args[2])
  case "import-legacy": if len(os.Args)!=3{return errors.New("usage: import-legacy /export/manifest.json")}; return s.importLegacy(ctx,os.Args[2])
  case "storage-verify": if len(os.Args)!=2{return errors.New("usage: storage-verify")};return s.verifyStorage(ctx)
  case "serve":
  default: return errors.New("unknown command")
  }
 }
 mux:=http.NewServeMux()
 mux.HandleFunc("GET /healthz",func(w http.ResponseWriter,r *http.Request){if s.db.Ping(r.Context())!=nil{problem(w,503,"unavailable");return};reply(w,200,map[string]bool{"ok":true})})
 mux.HandleFunc("POST /v1/auth/login",s.login)
 mux.HandleFunc("POST /v1/auth/refresh",s.refresh)
 mux.HandleFunc("POST /v1/auth/logout",s.logout)
 mux.HandleFunc("GET /v1/security",s.protected(func(w http.ResponseWriter,r *http.Request,u user){reply(w,200,map[string]bool{"e2eeRequired":s.strictE2EE})}))
 mux.HandleFunc("GET /v1/storage",s.protected(s.storageStatus))
 mux.HandleFunc("GET /v1/me",s.protected(func(w http.ResponseWriter,r *http.Request,u user){reply(w,200,u)}))
 mux.HandleFunc("GET /v1/library",s.protected(s.library))
 mux.HandleFunc("POST /v1/library/ops",s.protected(s.operation))
 mux.HandleFunc("GET /v1/changes",s.protected(s.changes))
 mux.HandleFunc("GET /v1/e2ee/presence",s.protected(s.listPresence))
 mux.HandleFunc("PUT /v1/e2ee/presence",s.protected(s.putPresence))
 mux.HandleFunc("POST /v1/e2ee/jam/{id}",s.protected(s.createJam))
 mux.HandleFunc("GET /v1/e2ee/jam/{id}",s.protected(s.getJam))
 mux.HandleFunc("PUT /v1/e2ee/jam/{id}",s.protected(s.updateJam))
 mux.HandleFunc("DELETE /v1/e2ee/jam/{id}",s.protected(s.deleteJam))
 mux.HandleFunc("GET /v1/e2ee/journal",s.protected(s.readJournal))
 mux.HandleFunc("POST /v1/e2ee/journal",s.protected(s.appendJournal))
 mux.HandleFunc("GET /v1/media/{id}",s.protected(s.media))
 mux.HandleFunc("HEAD /v1/media/{id}",s.protected(s.media))
 mux.HandleFunc("GET /v1/media/{id}/info",s.protected(s.mediaInfo))
 mux.HandleFunc("POST /v1/uploads",s.protected(s.beginUpload))
 mux.HandleFunc("HEAD /v1/uploads/{id}",s.protected(s.uploadStatus))
 mux.HandleFunc("PATCH /v1/uploads/{id}",s.protected(s.patchUpload))
 mux.HandleFunc("DELETE /v1/uploads/{id}",s.protected(s.cancelUpload))
 mux.HandleFunc("POST /v1/uploads/{id}/complete",s.protected(s.finishUpload))
 h:=&http.Server{Addr:env("CAVEY_LISTEN",":8080"),Handler:http.HandlerFunc(func(w http.ResponseWriter,r *http.Request){
  w.Header().Set("X-Content-Type-Options","nosniff"); w.Header().Set("Cache-Control","private, no-store")
  mux.ServeHTTP(w,r)
 }),ReadHeaderTimeout:5*time.Second,IdleTimeout:60*time.Second,MaxHeaderBytes:32768}
 stop,done:=signal.NotifyContext(ctx,os.Interrupt,syscall.SIGTERM);defer done()
 shutdownDone:=make(chan struct{})
 go func(){defer close(shutdownDone);<-stop.Done();c,cancel:=context.WithTimeout(context.Background(),40*time.Second);defer cancel();if h.Shutdown(c)!=nil{_ = h.Close()}}()
 log.Print("Cavey server listening on ",h.Addr)
 e=h.ListenAndServe()
 done()
 <-shutdownDone
 if e!=nil&&!errors.Is(e,http.ErrServerClosed){return e};return nil
}
func reply(w http.ResponseWriter,status int,v any){ w.Header().Set("Content-Type","application/json");w.WriteHeader(status);_ = json.NewEncoder(w).Encode(v) }
func problem(w http.ResponseWriter,status int,code string){reply(w,status,map[string]string{"error":code})}
func readJSON(w http.ResponseWriter,r *http.Request,v any) bool {
 r.Body=http.MaxBytesReader(w,r.Body,1<<20);d:=json.NewDecoder(r.Body);d.DisallowUnknownFields()
 if e:=d.Decode(v);e!=nil{problem(w,400,"invalid_json");return false}
 if e:=d.Decode(new(any));e!=io.EOF{problem(w,400,"invalid_json");return false};return true
}
func fail(w http.ResponseWriter,e error){log.Printf("request failed: %T",e);problem(w,500,"internal_error")}
func stdinPassword()(string,error){
 p,e:=bufio.NewReader(io.LimitReader(os.Stdin,1024)).ReadString('\n')
 if e!=nil && e!=io.EOF{return "",e};p=strings.TrimSuffix(strings.TrimSuffix(p,"\n"),"\r")
 if !validPassword(p){return "",errors.New("password must be 12-256 bytes")};return p,nil
}
func (s *server) createUser(ctx context.Context,args []string) error{
 if len(args)!=3{return errors.New("usage: user-create username email-or-- owner|admin|member; password via stdin")}
 name,email,role:=strings.ToLower(args[0]),strings.ToLower(args[1]),args[2]
 if !loginRE.MatchString(name) || (email!="-" && (len(email)>254 || !emailRE.MatchString(email))) || (role!="owner"&&role!="admin"&&role!="member"){return errors.New("invalid account arguments")}
 var em any;if email!="-" {em=email}
 p,e:=stdinPassword();if e!=nil{return e}
 _,e=s.db.Exec(ctx,"INSERT INTO cavey_users(id,username,email,password_hash,role) VALUES($1,$2,$3,$4,$5)",random(16),name,em,passwordHash(p),role);return e
}
func(s *server) changePassword(ctx context.Context,args []string) error{
 if len(args)!=1{return errors.New("usage: user-password username; password via stdin")}
 p,e:=stdinPassword();if e!=nil{return e}
 tx,e:=s.db.Begin(ctx);if e!=nil{return e};defer tx.Rollback(ctx)
 var id string;if e=tx.QueryRow(ctx,"UPDATE cavey_users SET password_hash=$1 WHERE username=$2 RETURNING id",passwordHash(p),strings.ToLower(args[0])).Scan(&id);e!=nil{return e}
 if _,e=tx.Exec(ctx,"DELETE FROM cavey_sessions WHERE user_id=$1",id);e!=nil{return e};return tx.Commit(ctx)
}
func(s *server) disableUser(ctx context.Context,name string)error{
 tx,e:=s.db.Begin(ctx);if e!=nil{return e};defer tx.Rollback(ctx)
 var id string;if e=tx.QueryRow(ctx,"UPDATE cavey_users SET disabled=true WHERE username=$1 RETURNING id",strings.ToLower(name)).Scan(&id);e!=nil{return e}
 if _,e=tx.Exec(ctx,"DELETE FROM cavey_sessions WHERE user_id=$1",id);e!=nil{return e};return tx.Commit(ctx)
}
func(s *server) allowLogin(key string)bool{
 s.limitMu.Lock();defer s.limitMu.Unlock();now:=time.Now()
 if len(s.limits)>4096{for k,a:=range s.limits{if now.After(a.until){delete(s.limits,k)}};if len(s.limits)>4096{return false}}
 a:=s.limits[key];if now.After(a.until){a=attempt{until:now.Add(time.Minute)}};a.count++;s.limits[key]=a;return a.count<=12
}
// API is only reachable on the private Docker network; Caddy overwrites untrusted XFF.
func clientIP(r *http.Request)string {
 x:=strings.Split(r.Header.Get("X-Forwarded-For"),",")
 if len(x)>0&&strings.TrimSpace(x[len(x)-1])!=""{return strings.TrimSpace(x[len(x)-1])}
 host,_,e:=net.SplitHostPort(r.RemoteAddr);if e==nil{return host};return r.RemoteAddr
}
func(s *server) login(w http.ResponseWriter,r *http.Request){
 var body struct{ Identifier string `json:"identifier"`; Password string `json:"password"` }
 if !readJSON(w,r,&body){return}
 id:=strings.ToLower(strings.TrimSpace(body.Identifier));if len(id)>254||len(id)==0||len(body.Password)>256{problem(w,401,"invalid_credentials");return}
 if !s.allowLogin("user:"+id)||!s.allowLogin("ip:"+clientIP(r)){problem(w,429,"rate_limited");return}
 select{case s.authSlots<-struct{}{}:defer func(){<-s.authSlots}();default:problem(w,429,"rate_limited");return}
 var u user;var hash string;var disabled bool
 ctx:=r.Context()
 e:=s.db.QueryRow(ctx,"SELECT id,username,coalesce(email,''),role,password_hash,disabled FROM cavey_users WHERE username=$1 OR email=$1",id).Scan(&u.ID,&u.Username,&u.Email,&u.Role,&hash,&disabled)
 if e!=nil && !errors.Is(e,pgx.ErrNoRows){fail(w,e);return}
 // Dummy hash with same Argon2 parameters keeps unknown accounts on the costly path.
 if errors.Is(e,pgx.ErrNoRows){hash="v1$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}
 ok:=verifyPassword(body.Password,hash)
 if e!=nil||!ok||disabled{problem(w,401,"invalid_credentials");return}
 t:=tokens{random(32),random(32),900,u}
 // Re-check the password hash and enabled state under row lock so password resets
 // and disable cannot race a login and leave a new session behind.
 tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var current string
 e=tx.QueryRow(ctx,"SELECT password_hash FROM cavey_users WHERE id=$1 AND NOT disabled FOR UPDATE",u.ID).Scan(&current)
 if errors.Is(e,pgx.ErrNoRows)|| (e==nil && current!=hash){problem(w,401,"invalid_credentials");return};if e!=nil{fail(w,e);return}
 _,e=tx.Exec(ctx,"DELETE FROM cavey_sessions WHERE user_id=$1 AND refresh_until<=now()",u.ID);if e!=nil{fail(w,e);return}
 _,e=tx.Exec(ctx,"INSERT INTO cavey_sessions VALUES($1,$2,$3,$4,now()+interval '15 minutes',now()+interval '30 days')",random(16),u.ID,digest(t.Access),digest(t.Refresh))
 if e!=nil{fail(w,e);return};if e=tx.Commit(ctx);e!=nil{fail(w,e);return};reply(w,200,t)
}
func(s *server) refresh(w http.ResponseWriter,r *http.Request){
 var body struct{Refresh string `json:"refreshToken"`};if !readJSON(w,r,&body){return}
 if !tokenOK(body.Refresh){problem(w,401,"invalid_session");return}
 t:=tokens{Access:random(32),Refresh:random(32),Expires:900}
 e:=s.db.QueryRow(r.Context(),`UPDATE cavey_sessions s SET access_hash=$2,refresh_hash=$3,access_until=now()+interval '15 minutes'
 FROM cavey_users u WHERE s.refresh_hash=$1 AND s.refresh_until>now() AND u.id=s.user_id AND NOT u.disabled
 RETURNING u.id,u.username,coalesce(u.email,''),u.role`,digest(body.Refresh),digest(t.Access),digest(t.Refresh)).Scan(&t.User.ID,&t.User.Username,&t.User.Email,&t.User.Role)
 if errors.Is(e,pgx.ErrNoRows){problem(w,401,"invalid_session");return};if e!=nil{fail(w,e);return};reply(w,200,t)
}
func bearer(r *http.Request)string{v:=r.Header.Get("Authorization");if !strings.HasPrefix(v,"Bearer "){return ""};return strings.TrimPrefix(v,"Bearer ")}
func(s *server) protected(h func(http.ResponseWriter,*http.Request,user))http.HandlerFunc{
 return func(w http.ResponseWriter,r *http.Request){t:=bearer(r);if !tokenOK(t){problem(w,401,"invalid_session");return}
 var u user;e:=s.db.QueryRow(r.Context(),`SELECT u.id,u.username,coalesce(u.email,''),u.role FROM cavey_sessions s JOIN cavey_users u ON u.id=s.user_id
 WHERE s.access_hash=$1 AND s.access_until>now() AND s.refresh_until>now() AND NOT u.disabled`,digest(t)).Scan(&u.ID,&u.Username,&u.Email,&u.Role)
 if errors.Is(e,pgx.ErrNoRows){problem(w,401,"invalid_session");return};if e!=nil{fail(w,e);return};h(w,r,u)}
}
func(s *server) logout(w http.ResponseWriter,r *http.Request){
 var body struct{Refresh string `json:"refreshToken"`};if !readJSON(w,r,&body){return}
 a,refresh:=bearer(r),body.Refresh
 if tokenOK(a)||tokenOK(refresh){
  if _,e:=s.db.Exec(r.Context(),"DELETE FROM cavey_sessions WHERE access_hash=$1 OR refresh_hash=$2",digest(a),digest(refresh));e!=nil{fail(w,e);return}
 }
 w.WriteHeader(204)
}
func(s *server) library(w http.ResponseWriter,r *http.Request,u user){
 var rev int64;var raw json.RawMessage
 e:=s.db.QueryRow(r.Context(),"SELECT revision,snapshot FROM cavey_library WHERE id=1").Scan(&rev,&raw);if e!=nil{fail(w,e);return}
 tag:=fmt.Sprintf("\"library-%d\"",rev);w.Header().Set("ETag",tag);if r.Header.Get("If-None-Match")==tag{w.WriteHeader(304);return}
 var d doc
 if e=json.Unmarshal(raw,&d);e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"revision":rev,"snapshot":visibleSnapshot(d,u)})
}
func(s *server) changes(w http.ResponseWriter,r *http.Request,u user){
 after,e:=strconv.ParseInt(r.URL.Query().Get("after"),10,64);if e!=nil||after<0{problem(w,400,"invalid_cursor");return}
 rows,e:=s.db.Query(r.Context(),"SELECT revision FROM cavey_changes WHERE revision>$1 ORDER BY revision LIMIT 200",after);if e!=nil{fail(w,e);return};defer rows.Close()
 events:=[]map[string]any{};for rows.Next(){var rev int64;if e=rows.Scan(&rev);e!=nil{fail(w,e);return};events=append(events,map[string]any{"revision":rev,"type":"library.changed"})};if e=rows.Err();e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"events":events})
}
