package main

import (
 "crypto/sha256"
 "encoding/hex"
 "encoding/json"
 "errors"
 "fmt"
 "io"
 "log"
 "net/http"
 "os"
 "path/filepath"
 "strconv"
 "strings"
 "time"

 "github.com/jackc/pgx/v5"

)
func(s *server) objectPath(hash string)string{return filepath.Join(s.root,"objects",hash[:2],hash)}
func(s *server) stagePath(id string)string{return filepath.Join(s.root,"staging",id)}
func(s *server) mediaInfo(w http.ResponseWriter,r *http.Request,u user){
 var hash,ct,kind string;var size int64;var meta json.RawMessage
 e:=s.db.QueryRow(r.Context(),"SELECT sha256,size,content_type,kind,metadata FROM cavey_objects WHERE id=$1 AND (kind IN ('audio','image') OR ($2 AND metadata->>'e2ee'='true'))",r.PathValue("id"),s.strictE2EE).Scan(&hash,&size,&ct,&kind,&meta)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"not_found");return};if e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"id":r.PathValue("id"),"size":size,"sha256":hash,"contentType":ct,"kind":kind,"metadata":meta})
}
func(s *server) media(w http.ResponseWriter,r *http.Request,u user){
 var hash,ct string;var size int64
 e:=s.db.QueryRow(r.Context(),"SELECT sha256,size,content_type FROM cavey_objects WHERE id=$1 AND (kind IN ('audio','image') OR ($2 AND metadata->>'e2ee'='true'))",r.PathValue("id"),s.strictE2EE).Scan(&hash,&size,&ct)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"not_found");return};if e!=nil{fail(w,e);return}
 if !hexRE.MatchString(hash){problem(w,500,"invalid_storage");return}
 f,e:=os.Open(s.objectPath(hash));if e!=nil{fail(w,e);return};defer f.Close()
 st,e:=f.Stat();if e!=nil||st.Size()!=size||!st.Mode().IsRegular(){problem(w,503,"storage_unavailable");return}
 w.Header().Set("Content-Type",ct);w.Header().Set("ETag","\"sha256-"+hash+"\"")
 // Limit multipart range amplification; single ranges, HEAD and If-Range work.
 if strings.Contains(r.Header.Get("Range"),","){problem(w,400,"multiple_ranges_unsupported");return}
 http.ServeContent(w,r,"",time.Time{},f)
}
var contentTypes=map[string]bool{"audio/mpeg":true,"audio/flac":true,"audio/ogg":true,"audio/opus":true,"audio/mp4":true,"audio/wav":true,"audio/x-wav":true,"audio/x-flac":true,"audio/x-m4a":true,"application/ogg":true,"image/jpeg":true,"image/png":true,"image/webp":true,"application/octet-stream":true}
func validContent(kind,ct string)bool{
 if !contentTypes[ct]{return false}
 if kind=="audio"{return strings.HasPrefix(ct,"audio/")||ct=="application/ogg"||ct=="application/octet-stream"}
 if kind=="image"{return strings.HasPrefix(ct,"image/")||ct=="application/octet-stream"};return false
}
func(s *server) beginUpload(w http.ResponseWriter,r *http.Request,u user){
 var b struct{Size int64 `json:"size"`; Hash string `json:"sha256"`; Kind string `json:"kind"`; CT string `json:"contentType"`; Metadata doc `json:"metadata"`; ObjectID string `json:"objectId"`}
 if !readJSON(w,r,&b){return}
 if b.Size<1||b.Size>s.maxUpload||!hexRE.MatchString(b.Hash)||!validContent(b.Kind,b.CT)||(b.Kind=="image"&&b.Size>20<<20){problem(w,400,"invalid_upload");return}
 if b.Metadata==nil{b.Metadata=doc{}}
 if s.strictE2EE{
  if b.CT!="application/octet-stream"||!uploadRE.MatchString(b.ObjectID)||!encryptedMeta(b.Metadata,b.Kind=="audio"){problem(w,400,"encrypted_object_required");return}
 }else if b.Kind=="audio"&&(strings.TrimSpace(str(b.Metadata["t"]))==""||len(str(b.Metadata["t"]))>2048){problem(w,400,"title_required");return}
 // Reserve at most 4 incomplete uploads per user; serialize reservations.
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 if _,e=tx.Exec(ctx,"SELECT id FROM cavey_users WHERE id=$1 FOR UPDATE",u.ID);e!=nil{fail(w,e);return}
 if _,e=tx.Exec(ctx,"SELECT pg_advisory_xact_lock(69813562)");e!=nil{fail(w,e);return}
 used,reserved,e:=storageTotals(ctx,tx);if e!=nil{fail(w,e);return}
 if !withinQuota(s.storageLimit,used,reserved,b.Size){problem(w,507,"storage_quota_exceeded");return}
 var count int;if e=tx.QueryRow(ctx,"SELECT count(*) FROM cavey_uploads WHERE user_id=$1 AND NOT completed",u.ID).Scan(&count);e!=nil{fail(w,e);return};if count>=4{problem(w,429,"too_many_uploads");return}
 id:=random(16);if s.strictE2EE{id=b.ObjectID;var exists bool;if e=tx.QueryRow(ctx,"SELECT EXISTS(SELECT 1 FROM cavey_objects WHERE id=$1 UNION ALL SELECT 1 FROM cavey_uploads WHERE id=$1)",id).Scan(&exists);e!=nil{fail(w,e);return};if exists{problem(w,409,"object_exists");return}};meta,e:=json.Marshal(b.Metadata);if e!=nil{fail(w,e);return}
 _,e=tx.Exec(ctx,"INSERT INTO cavey_uploads(id,user_id,size,sha256,kind,content_type,metadata) VALUES($1,$2,$3,$4,$5,$6,$7)",id,u.ID,b.Size,b.Hash,b.Kind,b.CT,meta)
 if e!=nil{fail(w,e);return};if e=tx.Commit(ctx);e!=nil{fail(w,e);return};reply(w,201,map[string]any{"id":id,"offset":0})
}
func(s *server) uploadStatus(w http.ResponseWriter,r *http.Request,u user){
 var offset,size int64;var done bool;e:=s.db.QueryRow(r.Context(),"SELECT received,size,completed FROM cavey_uploads WHERE id=$1 AND user_id=$2",r.PathValue("id"),u.ID).Scan(&offset,&size,&done)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"not_found");return};if e!=nil{fail(w,e);return}
 w.Header().Set("Upload-Offset",strconv.FormatInt(offset,10));w.Header().Set("Upload-Length",strconv.FormatInt(size,10));w.Header().Set("Upload-Complete",strconv.FormatBool(done));w.WriteHeader(204)
}
func(s *server) patchUpload(w http.ResponseWriter,r *http.Request,u user){
 id:=r.PathValue("id");offset,e:=strconv.ParseInt(r.Header.Get("Upload-Offset"),10,64);length:=r.ContentLength
 if !uploadRE.MatchString(id)||e!=nil||offset<0||length<1||length>8<<20{problem(w,400,"invalid_chunk");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var received,size int64;var done bool
 e=tx.QueryRow(ctx,"SELECT received,size,completed FROM cavey_uploads WHERE id=$1 AND user_id=$2 FOR UPDATE",id,u.ID).Scan(&received,&size,&done)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"not_found");return};if e!=nil{fail(w,e);return}
 if done||offset!=received||length>size-received{w.Header().Set("Upload-Offset",strconv.FormatInt(received,10));problem(w,409,"offset_conflict");return}
 f,e:=os.OpenFile(s.stagePath(id),os.O_CREATE|os.O_RDWR,0600);if e!=nil{fail(w,e);return};defer f.Close()
 st,e:=f.Stat();if e!=nil||st.Size()<received{problem(w,503,"staging_inconsistent");return}
 if e=f.Truncate(received);e!=nil{fail(w,e);return};if _,e=f.Seek(received,io.SeekStart);e!=nil{fail(w,e);return}
 r.Body=http.MaxBytesReader(w,r.Body,length)
 if n,e:=io.CopyN(f,r.Body,length);e!=nil||n!=length{_ = f.Truncate(received);problem(w,400,"incomplete_chunk");return}
 if e=f.Sync();e!=nil{fail(w,e);return}
 if _,e=tx.Exec(ctx,"UPDATE cavey_uploads SET received=$1 WHERE id=$2",received+length,id);e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return};w.Header().Set("Upload-Offset",strconv.FormatInt(received+length,10));w.WriteHeader(204)
}
func verifyFile(path string,expected int64,hash string)error{
 f,e:=os.Open(path);if e!=nil{return e};defer f.Close();h:=sha256.New();n,e:=io.Copy(h,f);if e!=nil{return e}
 if n!=expected||hex.EncodeToString(h.Sum(nil))!=hash{return errors.New("checksum mismatch")};return nil
}
// Link on the same filesystem makes publication atomic without removing staging
// before the DB transaction commits. The digest is never derived from user paths.
func(s *server) publishFile(stage,hash string,size int64)error{
 if !hexRE.MatchString(hash){return errors.New("invalid digest")};if e:=verifyFile(stage,size,hash);e!=nil{return e}
 target:=s.objectPath(hash);if e:=os.MkdirAll(filepath.Dir(target),0700);e!=nil{return e}
 if e:=os.Link(stage,target);e!=nil{if !errors.Is(e,os.ErrExist){return e};return verifyFile(target,size,hash)}
 dir,e:=os.Open(filepath.Dir(target));if e!=nil{return e};defer dir.Close();return dir.Sync()
}
func(s *server) finishUpload(w http.ResponseWriter,r *http.Request,u user){
 id:=r.PathValue("id");if !uploadRE.MatchString(id){problem(w,404,"not_found");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var received,size int64;var hash,kind,ct string;var raw []byte;var done bool
 e=tx.QueryRow(ctx,"SELECT received,size,sha256,kind,content_type,metadata,completed FROM cavey_uploads WHERE id=$1 AND user_id=$2 FOR UPDATE",id,u.ID).Scan(&received,&size,&hash,&kind,&ct,&raw,&done)
 if errors.Is(e,pgx.ErrNoRows){problem(w,404,"not_found");return};if e!=nil{fail(w,e);return}
 if done{reply(w,200,map[string]string{"id":id});return};if received!=size{problem(w,409,"upload_incomplete");return}
 plainSize:=size
 if s.strictE2EE{var meta doc;if e=json.Unmarshal(raw,&meta);e!=nil||!encryptedMeta(meta,kind=="audio"){problem(w,400,"encrypted_object_required");return};h,err:=readV2Header(s.stagePath(id),size);if err!=nil{problem(w,422,"invalid_encrypted_object");return};plainSize=h.PlainSize}
 if e=s.publishFile(s.stagePath(id),hash,size);e!=nil{log.Printf("publish failed: %T",e);problem(w,422,"checksum_or_storage_error");return}
 if _,e=tx.Exec(ctx,"INSERT INTO cavey_objects(id,sha256,size,kind,content_type,owner_id,metadata) VALUES($1,$2,$3,$4,$5,$6,$7)",id,hash,size,kind,ct,u.ID,raw);e!=nil{fail(w,e);return}
 if kind=="audio"{
  rev,d,e:=lockLibrary(ctx,tx);if e!=nil{fail(w,e);return}
  var meta doc;if e=json.Unmarshal(raw,&meta);e!=nil{fail(w,e);return}
  // Only metadata strings are accepted from the uploader, never ownership or paths.
  now:=time.Now().UTC().Format(time.RFC3339Nano)
  track:=doc{"s":"vps","t":str(meta["t"]),"sz":plainSize,"m":hash,"by":u.identity(),"ca":now,"ua":now,"us":"manual"}
  if s.strictE2EE{track["t"]="";track["e2ee"]=true;track["e2eeTrack"]=meta["e2eeTrack"]}else{for _,k:=range []string{"a","al","aa","y"}{if v:=str(meta[k]);v!=""&&len(v)<=2048{track[k]=v}}}
  sources:=arr(d["sources"]);found:=false;for _,v:=range sources{if str(asDoc(v)["id"])=="vps"{found=true}}
  if !found{d["sources"]=append(sources,doc{"id":"vps","name":"Cavey Server","by":u.identity(),"at":time.Now().UnixMilli()})}
  obj(d,"tracks")[id]=track
  if _,e=saveLibrary(ctx,tx,rev,d,u.ID,"upload-"+id,doc{"type":"track.created","id":id});e!=nil{fail(w,e);return}
 }
 if _,e=tx.Exec(ctx,"UPDATE cavey_uploads SET completed=true WHERE id=$1",id);e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return};_ = os.Remove(s.stagePath(id));reply(w,201,map[string]string{"id":id,"sha256":hash,"size":fmt.Sprint(size)})
}

func(s *server) cancelUpload(w http.ResponseWriter,r *http.Request,u user){
 id:=r.PathValue("id");if !uploadRE.MatchString(id){problem(w,404,"not_found");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 var done bool;e=tx.QueryRow(ctx,"SELECT completed FROM cavey_uploads WHERE id=$1 AND user_id=$2 FOR UPDATE",id,u.ID).Scan(&done)
 if errors.Is(e,pgx.ErrNoRows){w.WriteHeader(204);return};if e!=nil{fail(w,e);return};if done{problem(w,409,"already_complete");return}
 if _,e=tx.Exec(ctx,"DELETE FROM cavey_uploads WHERE id=$1",id);e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return}
 // Remove after commit: a failed transaction must leave staging recoverable.
 if e=os.Remove(s.stagePath(id));e!=nil&&!errors.Is(e,os.ErrNotExist){log.Print("staging cleanup pending")}
 w.WriteHeader(204)
}
