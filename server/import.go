package main

import (
 "context"
 "crypto/sha256"
 "encoding/hex"
 "encoding/json"
 "errors"
 "fmt"
 "io"
 "os"
 "path/filepath"
 "strings"
)
type legacyFile struct {
 ID string `json:"id"`
 SHA string `json:"sha256"`
 Size int64 `json:"size"`
 Kind string `json:"kind"`
 ContentType string `json:"contentType"`
 Metadata doc `json:"metadata"`
}
type legacyManifest struct {
 Version int `json:"version"`
 Complete bool `json:"complete"`
 LibraryID string `json:"libraryId"`
 Files []legacyFile `json:"files"`
 TrackIDs []string `json:"trackIds,omitempty"`
 ArchiveID string `json:"archiveId,omitempty"`
 IndexID string `json:"indexId,omitempty"`
}
func(s *server) importLegacy(ctx context.Context,path string)error{
 raw,e:=os.ReadFile(path);if e!=nil{return e};var m legacyManifest;if e=json.Unmarshal(raw,&m);e!=nil{return e}
 if !m.Complete||!objectRE.MatchString(m.LibraryID)||(s.strictE2EE&&m.Version!=3)||(!s.strictE2EE&&m.Version!=1){return errors.New("incomplete export or security mode mismatch")}
 root:=filepath.Dir(path);seen:=map[string]legacyFile{};var snapshot doc
 for _,f:=range m.Files{
  if !objectRE.MatchString(f.ID)||!hexRE.MatchString(f.SHA)||f.Size<1{return fmt.Errorf("invalid manifest entry %s",f.ID)}
  if _,ok:=seen[f.ID];ok{return errors.New("duplicate file ID")};seen[f.ID]=f
  p:=filepath.Join(root,"objects",f.ID)
  if e=verifyFile(p,f.Size,f.SHA);e!=nil{return fmt.Errorf("verify %s: %w",f.ID,e)}
  if s.strictE2EE{
   if f.ContentType!="application/octet-stream"||!encryptedMeta(f.Metadata,false)||len(f.Metadata)!=1||(f.Kind!="audio"&&f.Kind!="image"&&f.Kind!="aux"){return errors.New("encrypted export required")}
   if _,e=readV2Header(p,f.Size);e!=nil{return e}
  }else if f.ID==m.LibraryID{data,e:=os.ReadFile(p);if e!=nil{return e};if e=json.Unmarshal(data,&snapshot);e!=nil{return e}}
 }
 if s.strictE2EE{
  if seen[m.LibraryID].Kind!="aux"||seen[m.ArchiveID].Kind!="aux"||seen[m.IndexID].Kind!="aux"||m.LibraryID==m.ArchiveID||m.LibraryID==m.IndexID||m.ArchiveID==m.IndexID{return errors.New("encrypted catalog/archive/index missing")}
  tracks:=doc{};for _,id:=range m.TrackIDs{f,ok:=seen[id];if !ok||f.Kind!="audio"||tracks[id]!=nil{return errors.New("invalid encrypted track list")};h,e:=readV2Header(filepath.Join(root,"objects",id),f.Size);if e!=nil{return e};tracks[id]=doc{"s":"vps","t":"","sz":h.PlainSize,"m":f.SHA,"e2ee":true}}
  snapshot=doc{"v":1,"sources":[]any{},"tracks":tracks,"playlists":[]any{},"likes":doc{},"members":doc{},"edits":doc{},"hidden":[]any{},"e2eeCatalogId":m.LibraryID,"e2eeArchiveId":m.ArchiveID,"e2eeIndexId":m.IndexID}
  raw,e=json.Marshal(m);if e!=nil{return e}
 }
 if snapshot==nil||asDoc(snapshot["tracks"])==nil{return errors.New("library snapshot missing")}
 for id:=range asDoc(snapshot["tracks"]){if f,ok:=seen[id];!ok||f.Kind!="audio"{return fmt.Errorf("missing indexed audio %s",id)}}
 sum:=sha256.Sum256(raw);importID:=hex.EncodeToString(sum[:])
 // Import is offline-only; immutable objects are copied into same-filesystem staging.
 // DB is committed only after all referenced files pass verification.
 tx,e:=s.db.Begin(ctx);if e!=nil{return e};defer tx.Rollback(ctx)
 if _,e=tx.Exec(ctx,"SELECT pg_advisory_xact_lock(69813562)");e!=nil{return e}
 rev,_,e:=lockLibrary(ctx,tx);if e!=nil{return e}
 var already bool;if e=tx.QueryRow(ctx,"SELECT EXISTS(SELECT 1 FROM cavey_legacy_imports WHERE id=$1)",importID).Scan(&already);e!=nil{return e};if already{return nil}
 if rev!=0{return errors.New("refusing to overwrite an active library; use a fresh database for final import")}
 used,reserved,e:=storageTotals(ctx,tx);if e!=nil{return e}
 for _,f:=range m.Files{
  if !withinQuota(s.storageLimit,used,reserved,f.Size){return errors.New("import exceeds storage quota")}
  if f.Size>int64(^uint64(0)>>1)-used{return errors.New("storage size overflow")};used+=f.Size
 }
 for _,f:=range m.Files{
  ct:=f.ContentType;kind:=f.Kind;if kind!="audio"&&kind!="image"{kind="aux";ct="application/octet-stream"}else if !validContent(kind,ct){ct="application/octet-stream"}
  target:=s.objectPath(f.SHA)
  if _,e=os.Stat(target);e==nil{if e=verifyFile(target,f.Size,f.SHA);e!=nil{return e}}else{
   if !errors.Is(e,os.ErrNotExist){return e}
   tmp,e:=os.CreateTemp(filepath.Join(s.root,"staging"),"import-");if e!=nil{return e}
   p:=tmp.Name();src,e:=os.Open(filepath.Join(root,"objects",f.ID))
   if e==nil{_,e=io.Copy(tmp,src);src.Close()};if e==nil{e=tmp.Sync()};ce:=tmp.Close();if e==nil{e=ce}
   if e==nil{e=s.publishFile(p,f.SHA,f.Size)};_ = os.Remove(p);if e!=nil{return e}
  }
  meta:=f.Metadata;if meta==nil{meta=doc{}}
  data,e:=json.Marshal(meta);if e!=nil{return e}
  if _,e=tx.Exec(ctx,"INSERT INTO cavey_objects(id,sha256,size,kind,content_type,metadata) VALUES($1,$2,$3,$4,$5,$6)",f.ID,f.SHA,f.Size,kind,ct,data);e!=nil{return e}
 }
 // Import raw historical user files and all referenced assets without changing IDs.
 // They are not exposed as audio; social ledger normalization is a separate step.
 if _,e=tx.Exec(ctx,"INSERT INTO cavey_legacy_imports(id,manifest) VALUES($1,$2)",importID,raw);e!=nil{return e}
 if _,e=saveLibrary(ctx,tx,rev,snapshot,"","",doc{"type":"library.imported","files":len(m.Files),"legacyId":strings.TrimSpace(m.LibraryID)});e!=nil{return e}
 return tx.Commit(ctx)
}
