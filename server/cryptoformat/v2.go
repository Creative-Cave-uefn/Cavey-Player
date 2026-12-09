package cryptoformat

import (
 "crypto/sha256"
 "encoding/binary"
 "errors"
 "io"
 "crypto/rand"

 "golang.org/x/crypto/hkdf"
)

// V2 binds ciphertext to a logical object ID. A randomly generated 128-bit
// salt derives a fresh AES-256 key from a high-entropy 32-byte group root.
// Do not use a password as root. The root never goes to the API.
const V2HeaderSize=36
const V2Magic="CAVEY02!"
type V2Header struct { raw [V2HeaderSize]byte; PlainSize int64 }
func V2StoredSize(n int64)int64 {return V2HeaderSize+n+((n+ChunkSize-1)/ChunkSize)*TagSize}
func ParseV2Header(raw []byte,stored int64)(V2Header,error){
 var h V2Header
 if len(raw)!=V2HeaderSize||string(raw[:8])!=V2Magic||binary.BigEndian.Uint32(raw[8:12])!=ChunkSize{return h,errors.New("invalid v2 header")}
 n:=binary.BigEndian.Uint64(raw[12:20]);if n==0||n>uint64(MaxSize)||V2StoredSize(int64(n))!=stored{return h,errors.New("invalid v2 size")}
 copy(h.raw[:],raw);h.PlainSize=int64(n);return h,nil
}
func(h V2Header)key(root []byte,id string)([]byte,error){
 if len(root)!=32||len(id)==0||len(id)>300{return nil,errors.New("invalid root or object ID")}
 out:=make([]byte,32);_,e:=io.ReadFull(hkdf.New(sha256.New,root,h.raw[20:36],[]byte("cavey/v2/object/"+id)),out);return out,e
}
func(h V2Header)block(index int64,id string)([]byte,[]byte){
 nonce:=make([]byte,12);binary.BigEndian.PutUint32(nonce[8:],uint32(index))
 aad:=append([]byte{},h.raw[:]...);aad=append(aad,[]byte(id)...);aad=append(aad,nonce[8:]...)
 return nonce,aad
}
func EncryptV2(dst io.Writer,src io.Reader,n int64,root []byte,id string)error{
 if n<=0||n>MaxSize{return errors.New("invalid source size")}
 var h V2Header;h.PlainSize=n;copy(h.raw[:8],V2Magic);binary.BigEndian.PutUint32(h.raw[8:12],ChunkSize);binary.BigEndian.PutUint64(h.raw[12:20],uint64(n))
 if _,e:=rand.Read(h.raw[20:]);e!=nil{return e}
 key,e:=h.key(root,id);if e!=nil{return e};defer clear(key)
 a,e:=newAEAD(key);if e!=nil{return e}
 if _,e=dst.Write(h.raw[:]);e!=nil{return e}
 buf:=make([]byte,ChunkSize)
 for i,left:=int64(0),n;left>0;i++{k:=min(left,int64(ChunkSize));if _,e=io.ReadFull(src,buf[:k]);e!=nil{return e};nonce,aad:=h.block(i,id);if _,e=dst.Write(a.Seal(nil,nonce,buf[:k],aad));e!=nil{return e};left-=k}
 var extra [1]byte;if k,e:=src.Read(extra[:]);k!=0||e!=io.EOF{return errors.New("source size changed")};return nil
}
func DecryptV2Range(dst io.Writer,src io.ReaderAt,stored,start,end int64,root []byte,id string)error{
 raw:=make([]byte,V2HeaderSize);if _,e:=src.ReadAt(raw,0);e!=nil{return e}
 h,e:=ParseV2Header(raw,stored);if e!=nil{return e}
 if start<0||end<=start||end>h.PlainSize{return errors.New("invalid range")}
 key,e:=h.key(root,id);if e!=nil{return e};defer clear(key)
 a,e:=newAEAD(key);if e!=nil{return e}
 for i:=start/ChunkSize;i<=(end-1)/ChunkSize;i++{base:=i*ChunkSize;n:=min(int64(ChunkSize),h.PlainSize-base);ct:=make([]byte,n+TagSize)
  if _,e=src.ReadAt(ct,V2HeaderSize+i*(ChunkSize+TagSize));e!=nil{return e};nonce,aad:=h.block(i,id);pt,e:=a.Open(nil,nonce,ct,aad);if e!=nil{return errors.New("authentication failed")}
  if _,e=dst.Write(pt[max(start-base,0):min(end-base,n)]);e!=nil{return e}
 };return nil
}
