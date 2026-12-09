package main

import (
 "crypto/sha256"
 "encoding/base64"
 "encoding/hex"
 "errors"
 "net/http"
 "strconv"
 "strings"

 "cavey/server/cryptoformat"
 "github.com/jackc/pgx/v5"
)
type journalEntry struct {
 Seq int64 `json:"seq"`
 ID string `json:"id"`
 Previous string `json:"previous"`
 Hash string `json:"hash"`
 Ciphertext string `json:"ciphertext"`
}
func journalHash(raw []byte)string {h:=sha256.Sum256(raw);return hex.EncodeToString(h[:])}
func(s *server) readJournal(w http.ResponseWriter,r *http.Request,u user){
 if !s.strictE2EE{problem(w,409,"encrypted_mode_required");return}
 after,e:=strconv.ParseInt(r.URL.Query().Get("after"),10,64);if e!=nil||after<0{problem(w,400,"invalid_cursor");return}
 ctx:=r.Context()
 // Snapshot head and page consistently even when another device appends.
 tx,e:=s.db.BeginTx(ctx,pgx.TxOptions{IsoLevel:pgx.RepeatableRead,AccessMode:pgx.ReadOnly});if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var head int64;var hash string
 if e=tx.QueryRow(ctx,"SELECT seq,hash FROM cavey_e2ee_head WHERE id=1").Scan(&head,&hash);e!=nil{fail(w,e);return}
 if after>head{problem(w,409,"journal_cursor_ahead");return}
 rows,e:=tx.Query(ctx,"SELECT seq,op_id,previous,hash,ciphertext FROM cavey_e2ee_journal WHERE seq>$1 ORDER BY seq LIMIT 32",after)
 if e!=nil{fail(w,e);return}
 items:=[]journalEntry{}
 for rows.Next(){var j journalEntry;if e=rows.Scan(&j.Seq,&j.ID,&j.Previous,&j.Hash,&j.Ciphertext);e!=nil{rows.Close();fail(w,e);return};items=append(items,j)}
 e=rows.Err();rows.Close();if e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"head":head,"hash":hash,"entries":items})
}
func(s *server) appendJournal(w http.ResponseWriter,r *http.Request,u user){
 if !s.strictE2EE{problem(w,409,"encrypted_mode_required");return}
 var b struct{
  ID string `json:"id"`
  Base int64 `json:"base"`
  Previous string `json:"previous"`
  Ciphertext string `json:"ciphertext"`
 }
 if !readJSON(w,r,&b){return}
 raw,e:=base64.StdEncoding.Strict().DecodeString(b.Ciphertext)
 if e!=nil||!uploadRE.MatchString(b.ID)||b.Base<0||!hexRE.MatchString(b.Previous)||len(raw)<cryptoformat.V2HeaderSize||len(raw)>65536{problem(w,400,"invalid_encrypted_operation");return}
 if _,e=cryptoformat.ParseV2Header(raw[:cryptoformat.V2HeaderSize],int64(len(raw)));e!=nil{problem(w,400,"invalid_encrypted_operation");return}
 hash:=journalHash(raw);ctx:=r.Context()
 tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var seq int64;var previous string
 if e=tx.QueryRow(ctx,"SELECT seq,hash FROM cavey_e2ee_head WHERE id=1 FOR UPDATE").Scan(&seq,&previous);e!=nil{fail(w,e);return}
 var old journalEntry;var actor string
 e=tx.QueryRow(ctx,"SELECT seq,op_id,previous,hash,ciphertext,actor FROM cavey_e2ee_journal WHERE op_id=$1",b.ID).Scan(&old.Seq,&old.ID,&old.Previous,&old.Hash,&old.Ciphertext,&actor)
 if e==nil{
  if actor!=u.ID||old.Hash!=hash||old.Previous!=b.Previous||old.Seq!=b.Base+1{problem(w,409,"operation_id_conflict");return}
  reply(w,200,old);return
 }
 if !errors.Is(e,pgx.ErrNoRows){fail(w,e);return}
 if seq!=b.Base||previous!=b.Previous{problem(w,409,"journal_conflict");return}
 // Limit journal storage by entries per account per minute. A trusted group
 // member can still deliberately upload nonsense; no server plaintext access.
 var count int
 if e=tx.QueryRow(ctx,"SELECT count(*) FROM cavey_e2ee_journal WHERE actor=$1 AND created_at>now()-interval '1 minute'",u.ID).Scan(&count);e!=nil{fail(w,e);return}
 if count>=120{problem(w,429,"journal_rate_limit");return}
 // Journal is tied to an imported encrypted library, not the empty genesis DB.
 var index string
 if e=tx.QueryRow(ctx,"SELECT coalesce(snapshot->>'e2eeIndexId','') FROM cavey_library WHERE id=1").Scan(&index);e!=nil{fail(w,e);return}
 if strings.TrimSpace(index)==""{problem(w,409,"encrypted_library_not_initialized");return}
 seq++
 j:=journalEntry{seq,b.ID,b.Previous,hash,b.Ciphertext}
 if _,e=tx.Exec(ctx,"INSERT INTO cavey_e2ee_journal(seq,op_id,actor,previous,hash,ciphertext) VALUES($1,$2,$3,$4,$5,$6)",seq,b.ID,u.ID,b.Previous,hash,b.Ciphertext);e!=nil{fail(w,e);return}
 if _,e=tx.Exec(ctx,"UPDATE cavey_e2ee_head SET seq=$1,hash=$2 WHERE id=1",seq,hash);e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return};reply(w,201,j)
}
