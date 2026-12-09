// Package cryptoformat is a client-side format reference. The server does not
// call this package or receive the content keys. Do not enable production E2EE
// before device identity, authenticated key distribution and client integration.
package cryptoformat

import (
 "crypto/aes"
 "crypto/cipher"
 "crypto/rand"
 "encoding/binary"
 "errors"
 "io"
)
const HeaderSize=28
const ChunkSize=256*1024
const TagSize=16
const magic="CAVEY01!"
const MaxSize=int64(ChunkSize)*(1<<32)
type Header struct{ raw [HeaderSize]byte; PlainSize int64 }
func NewKey()([]byte,error){key:=make([]byte,32);_,e:=rand.Read(key);return key,e}
func newAEAD(key []byte)(cipher.AEAD,error){if len(key)!=32{return nil,errors.New("AES-256 key required")};b,e:=aes.NewCipher(key);if e!=nil{return nil,e};return cipher.NewGCM(b)}
func makeHeader(size int64)(Header,error){
 h:=Header{PlainSize:size};if size<=0||size>MaxSize{return h,errors.New("invalid plaintext length")}
 copy(h.raw[:8],magic);binary.BigEndian.PutUint32(h.raw[8:12],ChunkSize);binary.BigEndian.PutUint64(h.raw[12:20],uint64(size))
 _,e:=rand.Read(h.raw[20:28]);return h,e
}
func parseHeader(src io.ReaderAt,storedSize int64)(Header,error){
 var h Header;if _,e:=src.ReadAt(h.raw[:],0);e!=nil{return h,e}
 if string(h.raw[:8])!=magic||binary.BigEndian.Uint32(h.raw[8:12])!=ChunkSize{return h,errors.New("unsupported format")}
 n:=binary.BigEndian.Uint64(h.raw[12:20]);if n==0||n>uint64(MaxSize){return h,errors.New("invalid plaintext length")}
 h.PlainSize=int64(n);if h.StoredSize()!=storedSize{return h,errors.New("invalid ciphertext length")};return h,nil
}
func(h Header) StoredSize()int64{return HeaderSize+h.PlainSize+((h.PlainSize+ChunkSize-1)/ChunkSize)*TagSize}
func(h Header) block(index int64)(nonce,aad []byte){
 nonce=make([]byte,12);copy(nonce,h.raw[20:28]);binary.BigEndian.PutUint32(nonce[8:],uint32(index))
 aad=make([]byte,HeaderSize+4);copy(aad,h.raw[:]);binary.BigEndian.PutUint32(aad[HeaderSize:],uint32(index));return
}
// Encrypt requires a fresh random key per immutable object/version. Never
// resume encryption with a reused nonce/key pair; restart with a fresh key.
func Encrypt(dst io.Writer,src io.Reader,size int64,key []byte)(Header,error){
 a,e:=newAEAD(key);if e!=nil{return Header{},e};h,e:=makeHeader(size);if e!=nil{return h,e}
 if _,e=dst.Write(h.raw[:]);e!=nil{return h,e}
 buf:=make([]byte,ChunkSize)
 for index,remaining:=int64(0),size;remaining>0;index++{
  n:=min(remaining,int64(ChunkSize));if _,e=io.ReadFull(src,buf[:n]);e!=nil{return h,e}
  nonce,aad:=h.block(index);if _,e=dst.Write(a.Seal(nil,nonce,buf[:n],aad));e!=nil{return h,e};remaining-=n
 }
 var extra [1]byte;if n,e:=src.Read(extra[:]);n!=0||e!=io.EOF{return h,errors.New("plaintext length mismatch")}
 return h,nil
}
// DecryptRange writes authenticated plaintext in [start,end). ReaderAt can be
// backed by HTTP Range requests. Every chunk is authenticated before release.
func DecryptRange(dst io.Writer,src io.ReaderAt,storedSize,start,end int64,key []byte)error{
 a,e:=newAEAD(key);if e!=nil{return e};h,e:=parseHeader(src,storedSize);if e!=nil{return e}
 if start<0||end<=start||end>h.PlainSize{return errors.New("invalid plaintext range")}
 for index:=start/ChunkSize;index<=(end-1)/ChunkSize;index++{
  blockStart:=index*ChunkSize;length:=min(int64(ChunkSize),h.PlainSize-blockStart)
  ct:=make([]byte,length+TagSize);offset:=HeaderSize+index*(ChunkSize+TagSize)
  if _,e=src.ReadAt(ct,offset);e!=nil{return e}
  nonce,aad:=h.block(index);pt,e:=a.Open(nil,nonce,ct,aad);if e!=nil{return errors.New("authentication failed")}
  from,to:=max(start-blockStart,0),min(end-blockStart,length)
  if _,e=dst.Write(pt[from:to]);e!=nil{return e}
 }
 return nil
}
