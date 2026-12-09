// Run only on a trusted client/administration machine, never on a VPS whose
// operator must not learn the original data. No network or database access.
package main
import(
 "bytes"
 "crypto/rand"
 "crypto/sha256"
 "sort"
 "encoding/hex"
 "encoding/json"
 "errors"
 "fmt"
 "io"
 "os"
 "path/filepath"
 "regexp"
 "strings"
 "cavey/server/cryptoformat"
)
var shaRE=regexp.MustCompile("^[0-9a-f]{64}$")
var idRE=regexp.MustCompile("^[A-Za-z0-9_-]{1,256}$")
type entry struct {ID string `json:"id"`;SHA string `json:"sha256"`;Size int64 `json:"size"`;Kind string `json:"kind"`; CT string `json:"contentType"`; Metadata map[string]any `json:"metadata"`}
type manifest struct{Version int `json:"version"`;Complete bool `json:"complete"`;LibraryID string `json:"libraryId"`;Files []entry `json:"files"`;TrackIDs []string `json:"trackIds,omitempty"`;ArchiveID string `json:"archiveId,omitempty"`; IndexID string `json:"indexId,omitempty"`}
func main(){if e:=run(os.Args[1:]);e!=nil{fmt.Fprintln(os.Stderr,e);os.Exit(1)}}
func run(a []string)error{
 if len(a)==2&&a[0]=="keygen"{key,e:=cryptoformat.NewKey();if e!=nil{return e};defer clear(key);f,e:=os.OpenFile(a[1],os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return e};defer f.Close();_,e=fmt.Fprintln(f,hex.EncodeToString(key));if e!=nil{return e};return f.Sync()}
 if !(len(a)==4&&(a[0]=="seal-export"||a[0]=="unseal-export"||a[0]=="join-code"))&&!(len(a)==3&&a[0]=="verify-export")&&!(len(a)==5&&a[0]=="seal-object"){return errors.New("usage: cavey-seal keygen KEYFILE | cavey-seal seal-export KEYFILE SOURCE_MANIFEST NEW_OUTPUT_DIR | cavey-seal seal-object KEYFILE ID SOURCE NEW_DEST | cavey-seal verify-export KEYFILE SEALED_MANIFEST | cavey-seal unseal-export KEYFILE SEALED_MANIFEST NEW_OUTPUT_DIR | cavey-seal join-code KEYFILE SEALED_MANIFEST NEW_CODE_FILE")}
 keyText,e:=os.ReadFile(a[1]);if e!=nil{return e};defer clear(keyText)
 key,e:=hex.DecodeString(strings.TrimSpace(string(keyText)));if e!=nil||len(key)!=32{return errors.New("invalid key file")};defer clear(key)
 if a[0]=="verify-export"{_,e:=recoverExport(key,a[2],"");return e}
 if a[0]=="unseal-export"{_,e:=recoverExport(key,a[2],a[3]);return e}
 if a[0]=="join-code"{p,e:=recoverExport(key,a[2],"");if e!=nil{return e};return writeJoinCode(key,p,a[3])}
 if a[0]=="seal-object"{
  id:=a[2];if !idRE.MatchString(id)&&!(strings.HasSuffix(id,"/meta")&&idRE.MatchString(strings.TrimSuffix(id,"/meta"))){return errors.New("invalid object ID")}
  src,e:=os.Open(a[3]);if e!=nil{return e};defer src.Close();st,e:=src.Stat();if e!=nil{return e};if !st.Mode().IsRegular(){return errors.New("source must be a regular file")}
  dst,e:=os.OpenFile(a[4],os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return e};defer dst.Close()
  if e=cryptoformat.EncryptV2(dst,src,st.Size(),key,id);e!=nil{return e};return dst.Sync()
 }
 return seal(key,a[2],a[3])
}
func seal(key []byte,path,out string)error{
 raw,e:=readLimited(path,maxArchive);if e!=nil{return e};var m manifest
 if e=json.Unmarshal(raw,&m);e!=nil{return e};if m.Version!=1||!m.Complete||!idRE.MatchString(m.LibraryID){return errors.New("source export incomplete")}
 dir:=filepath.Join(filepath.Dir(path),"objects");seen:=map[string]entry{}
 for _,f:=range m.Files{if !idRE.MatchString(f.ID)||!shaRE.MatchString(f.SHA)||f.Size<=0{return errors.New("invalid source entry")};if _,ok:=seen[f.ID];ok{return errors.New("duplicate ID")};seen[f.ID]=f}
 if _,ok:=seen[m.LibraryID];!ok{return errors.New("missing catalog")}
 catalog,e:=readLimited(filepath.Join(dir,m.LibraryID),maxIndex);if e!=nil{return e}
 var lib struct{Tracks map[string]json.RawMessage `json:"tracks"`};if e=json.Unmarshal(catalog,&lib);e!=nil||lib.Tracks==nil{return errors.New("invalid catalog")}
 result:=manifest{Version:3,Complete:false,LibraryID:m.LibraryID,Files:[]entry{}}
 for id:=range lib.Tracks{if f,ok:=seen[id];!ok||f.Kind!="audio"{return errors.New("missing indexed track")};result.TrackIDs=append(result.TrackIDs,id)}
 sort.Strings(result.TrackIDs)
 if e=os.Mkdir(out,0700);e!=nil{return errors.New("output must be a new directory")}
 if e=os.Mkdir(filepath.Join(out,"objects"),0700);e!=nil{return e}
 write:=func(id,kind string,n int64,src io.Reader,expected string)error{
  dest,e:=os.OpenFile(filepath.Join(out,"objects",id),os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return e};defer dest.Close()
  ph,ch:=sha256.New(),sha256.New()
  if e=cryptoformat.EncryptV2(io.MultiWriter(dest,ch),io.TeeReader(src,ph),n,key,id);e!=nil{return e}
  if expected!=""&&hex.EncodeToString(ph.Sum(nil))!=expected{return errors.New("plaintext source checksum mismatch")}
  if e=dest.Sync();e!=nil{return e}
  result.Files=append(result.Files,entry{ID:id,SHA:hex.EncodeToString(ch.Sum(nil)),Size:cryptoformat.V2StoredSize(n),Kind:kind,CT:"application/octet-stream",Metadata:map[string]any{"e2ee":true}})
  return nil
 }
 for _,f:=range m.Files{src,e:=regularFile(filepath.Join(dir,f.ID));if e!=nil{return e};kind:=f.Kind;if kind!="audio"&&kind!="image"{kind="aux"};if f.ID==m.LibraryID{kind="aux"}
  e=write(f.ID,kind,f.Size,src,f.SHA);src.Close();if e!=nil{return fmt.Errorf("seal %s: %w",f.ID,e)}
 }
 var id [16]byte;if _,e=rand.Read(id[:]);e!=nil{return e};result.ArchiveID=hex.EncodeToString(id[:]);if _,ok:=seen[result.ArchiveID];ok{return errors.New("archive ID collision")}
 if e=write(result.ArchiveID,"aux",int64(len(raw)),bytes.NewReader(raw),"");e!=nil{return e}
 // The authenticated index binds all original objects (including the archived
 // private manifest) to their immutable ciphertext headers and hashes.
 idx:=trustedIndex{Version:1,LibraryID:result.LibraryID,ArchiveID:result.ArchiveID,TrackIDs:result.TrackIDs,Objects:map[string]objectPin{}}
 for _,f:=range result.Files{pin,e:=pinFor(filepath.Join(out,"objects",f.ID),f);if e!=nil{return e};idx.Objects[f.ID]=pin}
 if _,e=rand.Read(id[:]);e!=nil{return e};result.IndexID=hex.EncodeToString(id[:]);if _,ok:=idx.Objects[result.IndexID];ok{return errors.New("index ID collision")}
 indexRaw,e:=json.Marshal(idx);if e!=nil{return e};if len(indexRaw)>maxIndex{return errors.New("authenticated index exceeds supported client limit")}
 if e=write(result.IndexID,"aux",int64(len(indexRaw)),bytes.NewReader(indexRaw),"");e!=nil{return e}
 result.Complete=true;b,e:=json.MarshalIndent(result,"","  ");if e!=nil{return e}
 f,e:=os.OpenFile(filepath.Join(out,"manifest.json"),os.O_CREATE|os.O_EXCL|os.O_WRONLY,0600);if e!=nil{return e};defer f.Close()
 if _,e=f.Write(b);e!=nil{return e};return f.Sync()
}
