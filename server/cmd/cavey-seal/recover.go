package main

import (
 "bytes"
 "crypto/sha256"
 "encoding/base64"
 "encoding/hex"
 "encoding/json"
 "errors"
 "fmt"
 "io"
 "os"
 "path/filepath"

 "cavey/server/cryptoformat"
)

const maxIndex=32*1024*1024
const maxArchive=128*1024*1024
type objectPin struct {
 ID string `json:"id"`
 SHA string `json:"sha256"`
 Size int64 `json:"size"`
 Header string `json:"header"`
 Kind string `json:"kind"`
}
type trustedIndex struct {
 Version int `json:"version"`
 LibraryID string `json:"libraryId"`
 ArchiveID string `json:"archiveId"`
 TrackIDs []string `json:"trackIds"`
 Objects map[string]objectPin `json:"objects"`
}

func regularFile(path string)(*os.File,error){
 st,e:=os.Lstat(path);if e!=nil{return nil,e};if !st.Mode().IsRegular(){return nil,errors.New("expected a regular file")}
 return os.Open(path)
}
func readLimited(path string,limit int64)([]byte,error){
 f,e:=regularFile(path);if e!=nil{return nil,e};defer f.Close()
 b,e:=io.ReadAll(io.LimitReader(f,limit+1));if e!=nil{return nil,e};if int64(len(b))>limit{return nil,errors.New("manifest exceeds limit")};return b,nil
}
func pinFor(path string,f entry)(objectPin,error){
 var p objectPin
 file,e:=regularFile(path);if e!=nil{return p,e};defer file.Close()
 raw:=make([]byte,cryptoformat.V2HeaderSize);if _,e=io.ReadFull(file,raw);e!=nil{return p,e}
 if _,e=cryptoformat.ParseV2Header(raw,f.Size);e!=nil{return p,e}
 return objectPin{ID:f.ID,SHA:f.SHA,Size:f.Size,Header:hex.EncodeToString(raw),Kind:f.Kind},nil
}

// Check the ciphertext hash, its authenticated header, and the complete GCM
// stream. The original manifest's plaintext SHA is checked on every recovered file.
func decryptObject(path string,p objectPin,key []byte,out io.Writer,expected *entry,limit int64)(int64,error){
 file,e:=regularFile(path);if e!=nil{return 0,e};defer file.Close()
 st,e:=file.Stat();if e!=nil{return 0,e};if st.Size()!=p.Size{return 0,errors.New("ciphertext size mismatch")}
 raw:=make([]byte,cryptoformat.V2HeaderSize);if _,e=io.ReadFull(file,raw);e!=nil{return 0,e}
 if hex.EncodeToString(raw)!=p.Header{return 0,errors.New("ciphertext header mismatch")}
 h,e:=cryptoformat.ParseV2Header(raw,p.Size);if e!=nil{return 0,e}
 if limit>0&&h.PlainSize>limit{return 0,errors.New("plaintext exceeds limit")}
 if expected!=nil&&h.PlainSize!=expected.Size{return 0,errors.New("original size mismatch")}
 if _,e=file.Seek(0,io.SeekStart);e!=nil{return 0,e}
 ch:=sha256.New();if n,e:=io.Copy(ch,file);e!=nil||n!=p.Size{return 0,errors.New("incomplete ciphertext")}
 if hex.EncodeToString(ch.Sum(nil))!=p.SHA{return 0,errors.New("ciphertext digest mismatch")}
 ph:=sha256.New()
 if e=cryptoformat.DecryptV2Range(io.MultiWriter(out,ph),file,p.Size,0,h.PlainSize,key,p.ID);e!=nil{return 0,e}
 if expected!=nil&&hex.EncodeToString(ph.Sum(nil))!=expected.SHA{return 0,errors.New("original SHA-256 mismatch")}
 return h.PlainSize,nil
}
func validateEntries(m manifest)(map[string]entry,error){
 out:=map[string]entry{}
 for _,f:=range m.Files{
  if !idRE.MatchString(f.ID)||!shaRE.MatchString(f.SHA)||f.Size<1{return nil,errors.New("invalid manifest object")}
  if _,ok:=out[f.ID];ok{return nil,errors.New("duplicate object ID")}
  out[f.ID]=f
 }
 return out,nil
}
func equalIDs(a,b []string)bool{
 if len(a)!=len(b){return false};seen:=map[string]bool{}
 for _,v:=range a{if seen[v]||!idRE.MatchString(v){return false};seen[v]=true}
 for _,v:=range b{if !seen[v]{return false};delete(seen,v)}
 return len(seen)==0
}
func recoverExport(key []byte,path,out string)(objectPin,error){
 var empty objectPin
 raw,e:=readLimited(path,maxArchive);if e!=nil{return empty,e};var m manifest
 if e=json.Unmarshal(raw,&m);e!=nil{return empty,e}
 if m.Version!=3||!m.Complete||!idRE.MatchString(m.LibraryID)||!idRE.MatchString(m.ArchiveID)||!idRE.MatchString(m.IndexID)||
 m.LibraryID==m.ArchiveID||m.LibraryID==m.IndexID||m.ArchiveID==m.IndexID{return empty,errors.New("trusted v3 export required")}
 files,e:=validateEntries(m);if e!=nil{return empty,e}
 for _,id:=range []string{m.LibraryID,m.ArchiveID,m.IndexID}{if f,ok:=files[id];!ok||f.Kind!="aux"{return empty,errors.New("catalog/archive/index missing")}}
 dir:=filepath.Join(filepath.Dir(path),"objects")
 for _,f:=range files{if f.CT!="application/octet-stream"||len(f.Metadata)!=1||f.Metadata["e2ee"]!=true||(f.Kind!="aux"&&f.Kind!="audio"&&f.Kind!="image"){return empty,errors.New("invalid sealed metadata")}}
 indexPin,e:=pinFor(filepath.Join(dir,m.IndexID),files[m.IndexID]);if e!=nil{return empty,e}
 var ib bytes.Buffer
 if _,e=decryptObject(filepath.Join(dir,m.IndexID),indexPin,key,&ib,nil,maxIndex);e!=nil{return empty,e}
 var idx trustedIndex;if e=json.Unmarshal(ib.Bytes(),&idx);e!=nil{return empty,e}
 if idx.Version!=1||idx.LibraryID!=m.LibraryID||idx.ArchiveID!=m.ArchiveID||!equalIDs(idx.TrackIDs,m.TrackIDs)||len(idx.Objects)!=len(files)-1{return empty,errors.New("authenticated index mismatch")}
 if _,ok:=idx.Objects[m.IndexID];ok{return empty,errors.New("index contains itself")}
 for id,f:=range files{if id==m.IndexID{continue};p,ok:=idx.Objects[id];if !ok||p.ID!=id||p.SHA!=f.SHA||p.Size!=f.Size||p.Kind!=f.Kind{return empty,errors.New("authenticated inventory mismatch")}}
 var archive bytes.Buffer
 if _,e=decryptObject(filepath.Join(dir,m.ArchiveID),idx.Objects[m.ArchiveID],key,&archive,nil,maxArchive);e!=nil{return empty,e}
 var source manifest;if e=json.Unmarshal(archive.Bytes(),&source);e!=nil{return empty,e}
 if source.Version!=1||!source.Complete||source.LibraryID!=m.LibraryID{return empty,errors.New("original archive mismatch")}
 originals,e:=validateEntries(source);if e!=nil{return empty,e}
 if len(originals)!=len(idx.Objects)-1{return empty,errors.New("original inventory mismatch")}
 if _,ok:=originals[m.LibraryID];!ok{return empty,errors.New("original catalog missing")}
 var tmp string
 if out!=""{
  if _,e=os.Lstat(out);!errors.Is(e,os.ErrNotExist){return empty,errors.New("restore destination must not exist")}
  tmp,e=os.MkdirTemp(filepath.Dir(out),".cavey-restore-");if e!=nil{return empty,e}
  defer os.RemoveAll(tmp)
  if e=os.Mkdir(filepath.Join(tmp,"objects"),0700);e!=nil{return empty,e}
 }
 for id,f:=range originals{
  p,ok:=idx.Objects[id];if !ok||id==m.ArchiveID||id==m.IndexID{return empty,errors.New("original object missing from index")}
  var outWriter io.Writer=io.Discard;var dest *os.File
  if tmp!=""{dest,e=os.OpenFile(filepath.Join(tmp,"objects",id),os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return empty,e};outWriter=dest}
  var catalog bytes.Buffer;limit:=int64(0)
  if id==m.LibraryID{outWriter=io.MultiWriter(outWriter,&catalog);limit=maxIndex}
  _,err:=decryptObject(filepath.Join(dir,id),p,key,outWriter,&f,limit)
  if dest!=nil{if err==nil{err=dest.Sync()};ce:=dest.Close();if err==nil{err=ce}}
  if err!=nil{return empty,fmt.Errorf("verify object %s: %w",id,err)}
  if id==m.LibraryID{
   var lib struct{Tracks map[string]json.RawMessage `json:"tracks"`}
   if e=json.Unmarshal(catalog.Bytes(),&lib);e!=nil||lib.Tracks==nil{return empty,errors.New("invalid catalog")}
   ids:=[]string{};for id:=range lib.Tracks{if originals[id].Kind!="audio"||idx.Objects[id].Kind!="audio"{return empty,errors.New("catalog points to missing audio")};ids=append(ids,id)}
   if !equalIDs(ids,idx.TrackIDs){return empty,errors.New("catalog track list mismatch")}
  }
 }
 if tmp!=""{
  f,e:=os.OpenFile(filepath.Join(tmp,"manifest.json"),os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return empty,e}
  _,e=f.Write(archive.Bytes());if e==nil{e=f.Sync()};ce:=f.Close();if e==nil{e=ce};if e!=nil{return empty,e}
  if _,e=os.Lstat(out);!errors.Is(e,os.ErrNotExist){return empty,errors.New("restore destination appeared")}
  if e=os.Rename(tmp,out);e!=nil{return empty,e}
 }
 fmt.Fprintf(os.Stderr,"Verified %d original objects and authenticated index\n",len(originals))
 return indexPin,nil
}
func writeJoinCode(key []byte,p objectPin,path string)error{
 raw,e:=json.Marshal(struct{Version int `json:"v"`;Root string `json:"root"`;Index objectPin `json:"index"`}{1,hex.EncodeToString(key),p});if e!=nil{return e}
 defer clear(raw)
 code:=base64.RawURLEncoding.EncodeToString(raw)
 f,e:=os.OpenFile(path,os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return e};defer f.Close()
 if _,e=fmt.Fprintln(f,"CAVEYJOIN1:"+code);e!=nil{return e};return f.Sync()
}
