package main

import (
 "context"
 "errors"
 "fmt"
 "net/http"
 "os"
 "path/filepath"

 "github.com/jackc/pgx/v5"
)

type storageQuerier interface{
 QueryRow(context.Context,string,...any)pgx.Row
}
func storageTotals(ctx context.Context,q storageQuerier)(used,reserved int64,e error){
 e=q.QueryRow(ctx,`SELECT
 COALESCE((SELECT sum(size) FROM cavey_objects),0)::bigint,
 COALESCE((SELECT sum(size) FROM cavey_uploads WHERE NOT completed),0)::bigint`).Scan(&used,&reserved)
 return
}
// Logical quota includes reservations, not filesystem free space. Count every
// object ID, even if a digest is shared; conservative under deduplication.
func withinQuota(limit,used,reserved,extra int64)bool{
 if used<0||reserved<0||extra<0{return false}
 if limit==0{return true}
 return used<=limit&&reserved<=limit-used&&extra<=limit-used-reserved
}
func(s *server) storageStatus(w http.ResponseWriter,r *http.Request,u user){
 used,reserved,e:=storageTotals(r.Context(),s.db);if e!=nil{fail(w,e);return}
 reply(w,200,map[string]any{"usedBytes":used,"reservedBytes":reserved,"limitBytes":s.storageLimit})
}

// Offline verification: read every referenced blob and validate the DB's
// upload offsets. No repair, deletion, or key access. Stop API and CLI writers.
func(s *server) verifyStorage(ctx context.Context)error{
 tx,e:=s.db.BeginTx(ctx,pgx.TxOptions{IsoLevel:pgx.RepeatableRead,AccessMode:pgx.ReadOnly});if e!=nil{return e};defer tx.Rollback(ctx)
 rows,e:=tx.Query(ctx,"SELECT id,sha256,size FROM cavey_objects ORDER BY id");if e!=nil{return e}
 type object struct{id,hash string;size int64}
 objects:=[]object{}
 for rows.Next(){var o object;if e=rows.Scan(&o.id,&o.hash,&o.size);e!=nil{rows.Close();return e};objects=append(objects,o)}
 e=rows.Err();rows.Close();if e!=nil{return e}
 checked:=map[string]int64{}
 for _,o:=range objects{
  if !objectRE.MatchString(o.id)||!hexRE.MatchString(o.hash)||o.size<=0{return errors.New("invalid object record")}
  if size,ok:=checked[o.hash];ok{if size!=o.size{return errors.New("conflicting digest sizes")};continue}
  path:=s.objectPath(o.hash)
  st,e:=os.Lstat(path);if e!=nil||!st.Mode().IsRegular()||st.Size()!=o.size{return fmt.Errorf("missing or invalid object %s",o.id)}
  if e=verifyFile(path,o.size,o.hash);e!=nil{return fmt.Errorf("object checksum failed %s: %w",o.id,e)}
  if s.strictE2EE{if _,e=readV2Header(path,o.size);e!=nil{return fmt.Errorf("invalid encrypted object %s: %w",o.id,e)}}
  checked[o.hash]=o.size
 }
 rows,e=tx.Query(ctx,"SELECT id,received,size FROM cavey_uploads WHERE NOT completed ORDER BY id");if e!=nil{return e}
 defer rows.Close()
 pending:=0
 for rows.Next(){
  var id string;var offset,size int64
  if e=rows.Scan(&id,&offset,&size);e!=nil{return e}
  if !uploadRE.MatchString(id)||offset<0||offset>size{return errors.New("invalid upload record")}
  st,e:=os.Lstat(filepath.Join(s.root,"staging",id))
  if errors.Is(e,os.ErrNotExist)&&offset==0{pending++;continue}
  if e!=nil||!st.Mode().IsRegular()||st.Size()<offset||st.Size()>size{return fmt.Errorf("invalid upload staging %s",id)}
  // A crash between fsync and DB commit may leave uncommitted trailing bytes.
  // patchUpload truncates these on the next authenticated write.
  pending++
 }
 if e=rows.Err();e!=nil{return e};rows.Close()
 var missing int64
 if e=tx.QueryRow(ctx,`SELECT count(*) FROM cavey_uploads u LEFT JOIN cavey_objects o ON o.id=u.id
 WHERE u.completed AND (o.id IS NULL OR o.sha256<>u.sha256 OR o.size<>u.size)`).Scan(&missing);e!=nil{return e}
 if missing!=0{return errors.New("completed uploads missing immutable objects")}
 if e=tx.Commit(ctx);e!=nil{return e}
 fmt.Printf("Verified %d object IDs (%d unique digests), %d pending uploads\n",len(objects),len(checked),pending)
 return nil
}
