package main

import (
 "encoding/base64"
 "errors"
 "net/http"
 "time"

 "cavey/server/cryptoformat"
 "github.com/jackc/pgx/v5"
)

func validEphemeralCipher(s string,max int)bool{
 if len(s)>((max+2)/3)*4{return false}
 raw,e:=base64.StdEncoding.Strict().DecodeString(s)
 if e!=nil||len(raw)<cryptoformat.V2HeaderSize||len(raw)>max{return false}
 _,e=cryptoformat.ParseV2Header(raw[:cryptoformat.V2HeaderSize],int64(len(raw)))
 return e==nil
}
func(s *server) ephemeralMode(w http.ResponseWriter)bool{
 if !s.strictE2EE{problem(w,409,"encrypted_mode_required");return false};return true
}
type ephemeralInput struct{
 Base int64 `json:"base"`
 Ciphertext string `json:"ciphertext"`
}
type presenceRow struct{
 UserID string `json:"userId"`
 Ciphertext string `json:"ciphertext"`
 Updated int64 `json:"updated"`
}
func(s *server) putPresence(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 var b struct{Ciphertext string `json:"ciphertext"`}
 if !readJSON(w,r,&b){return}
 if !validEphemeralCipher(b.Ciphertext,8192){problem(w,400,"invalid_presence");return}
 tag,e:=s.db.Exec(r.Context(),`INSERT INTO cavey_e2ee_presence(user_id,ciphertext,updated_at)
 VALUES($1,$2,clock_timestamp()) ON CONFLICT(user_id) DO UPDATE SET
 ciphertext=excluded.ciphertext,updated_at=excluded.updated_at
 WHERE cavey_e2ee_presence.updated_at<clock_timestamp()-interval '2 seconds'`,u.ID,b.Ciphertext)
 if e!=nil{fail(w,e);return};if tag.RowsAffected()!=1{problem(w,429,"presence_rate_limit");return}
 reply(w,200,map[string]bool{"ok":true})
}
func(s *server) listPresence(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 rows,e:=s.db.Query(r.Context(),`SELECT p.user_id,p.ciphertext,p.updated_at FROM cavey_e2ee_presence p
 JOIN cavey_users u ON u.id=p.user_id AND NOT u.disabled
 WHERE p.updated_at>clock_timestamp()-interval '45 seconds' ORDER BY p.updated_at DESC LIMIT 128`)
 if e!=nil{fail(w,e);return};defer rows.Close()
 items:=[]presenceRow{}
 for rows.Next(){var p presenceRow;var at time.Time;if e=rows.Scan(&p.UserID,&p.Ciphertext,&at);e!=nil{fail(w,e);return};p.Updated=at.UnixMilli();items=append(items,p)}
 if e=rows.Err();e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"now":time.Now().UnixMilli(),"entries":items})
}
type jamRow struct{
 ID string `json:"id"`
 Seq int64 `json:"seq"`
 Ciphertext string `json:"ciphertext"`
 Updated int64 `json:"updated"`
 Now int64 `json:"now"`
}
func jamResponse(id string,seq int64,ct string,at time.Time)jamRow{return jamRow{id,seq,ct,at.UnixMilli(),time.Now().UnixMilli()}}
func(s *server) createJam(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 id:=r.PathValue("id");var b ephemeralInput
 if !readJSON(w,r,&b){return}
 if !uploadRE.MatchString(id)||b.Base!=0||!validEphemeralCipher(b.Ciphertext,65536){problem(w,400,"invalid_jam");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 if _,e=tx.Exec(ctx,"SELECT id FROM cavey_users WHERE id=$1 FOR UPDATE",u.ID);e!=nil{fail(w,e);return}
 // One active room per account. Expired rooms are never resurrected.
 if _,e=tx.Exec(ctx,"DELETE FROM cavey_e2ee_jam WHERE expires_at<=clock_timestamp()");e!=nil{fail(w,e);return}
 var oldID,oldCT string;var seq int64;var at time.Time
 e=tx.QueryRow(ctx,"SELECT id,seq,ciphertext,updated_at FROM cavey_e2ee_jam WHERE host_id=$1",u.ID).Scan(&oldID,&seq,&oldCT,&at)
 if e==nil{
  if oldID==id&&seq==1&&oldCT==b.Ciphertext{reply(w,200,jamResponse(id,seq,oldCT,at));return}
  problem(w,409,"active_room_exists");return
 }
 if !errors.Is(e,pgx.ErrNoRows){fail(w,e);return}
 tag,e:=tx.Exec(ctx,`INSERT INTO cavey_e2ee_jam(id,host_id,seq,ciphertext,updated_at,expires_at)
 VALUES($1,$2,1,$3,clock_timestamp(),clock_timestamp()+interval '90 seconds') ON CONFLICT DO NOTHING`,id,u.ID,b.Ciphertext)
 if e!=nil{fail(w,e);return};if tag.RowsAffected()!=1{problem(w,409,"jam_conflict");return}
 if e=tx.QueryRow(ctx,"SELECT updated_at FROM cavey_e2ee_jam WHERE id=$1",id).Scan(&at);e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return};reply(w,201,jamResponse(id,1,b.Ciphertext,at))
}
func(s *server) getJam(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 id:=r.PathValue("id");if !uploadRE.MatchString(id){problem(w,404,"jam_not_found");return}
 var seq int64;var ct string;var at time.Time
 e:=s.db.QueryRow(r.Context(),`SELECT j.seq,j.ciphertext,j.updated_at FROM cavey_e2ee_jam j
 JOIN cavey_users u ON u.id=j.host_id AND NOT u.disabled
 WHERE j.id=$1 AND j.expires_at>clock_timestamp()`,id).Scan(&seq,&ct,&at)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"jam_not_found");return};if e!=nil{fail(w,e);return}
 reply(w,200,jamResponse(id,seq,ct,at))
}
func(s *server) updateJam(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 id:=r.PathValue("id");var b ephemeralInput
 if !readJSON(w,r,&b){return}
 if !uploadRE.MatchString(id)||b.Base<1||b.Base>10000000||!validEphemeralCipher(b.Ciphertext,65536){problem(w,400,"invalid_jam");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var host,ct string;var seq int64;var at time.Time
 e=tx.QueryRow(ctx,"SELECT host_id,seq,ciphertext,updated_at FROM cavey_e2ee_jam WHERE id=$1 AND expires_at>clock_timestamp() FOR UPDATE",id).Scan(&host,&seq,&ct,&at)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"jam_not_found");return};if e!=nil{fail(w,e);return}
 if host!=u.ID{problem(w,403,"jam_host_required");return}
 if seq==b.Base+1&&ct==b.Ciphertext{reply(w,200,jamResponse(id,seq,ct,at));return}
 if seq!=b.Base{problem(w,409,"jam_conflict");return}
 if time.Since(at)<500*time.Millisecond{problem(w,429,"jam_rate_limit");return}
 seq++
 e=tx.QueryRow(ctx,`UPDATE cavey_e2ee_jam SET seq=$2,ciphertext=$3,
 updated_at=clock_timestamp(),expires_at=clock_timestamp()+interval '90 seconds' WHERE id=$1 RETURNING updated_at`,id,seq,b.Ciphertext).Scan(&at)
 if e!=nil{fail(w,e);return};if e=tx.Commit(ctx);e!=nil{fail(w,e);return}
 reply(w,200,jamResponse(id,seq,b.Ciphertext,at))
}
func(s *server) deleteJam(w http.ResponseWriter,r *http.Request,u user){
 if !s.ephemeralMode(w){return}
 id:=r.PathValue("id");if !uploadRE.MatchString(id){problem(w,404,"jam_not_found");return}
 tag,e:=s.db.Exec(r.Context(),"DELETE FROM cavey_e2ee_jam WHERE id=$1 AND host_id=$2",id,u.ID)
 if e!=nil{fail(w,e);return};if tag.RowsAffected()!=1{problem(w,404,"jam_not_found");return};w.WriteHeader(204)
}
