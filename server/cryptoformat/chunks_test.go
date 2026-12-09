package cryptoformat
import("bytes";"testing")
func TestRangeAndAuthentication(t *testing.T){
 original:=bytes.Repeat([]byte{0,1,2,255,42},130000)
 key,e:=NewKey();if e!=nil{t.Fatal(e)}
 var encrypted bytes.Buffer;h,e:=Encrypt(&encrypted,bytes.NewReader(original),int64(len(original)),key);if e!=nil{t.Fatal(e)}
 if h.StoredSize()!=int64(encrypted.Len()){t.Fatal("length")}
 var out bytes.Buffer
 if e=DecryptRange(&out,bytes.NewReader(encrypted.Bytes()),int64(encrypted.Len()),ChunkSize-3,ChunkSize+19,key);e!=nil{t.Fatal(e)}
 if !bytes.Equal(out.Bytes(),original[ChunkSize-3:ChunkSize+19]){t.Fatal("range mismatch")}
 out.Reset();if e=DecryptRange(&out,bytes.NewReader(encrypted.Bytes()),int64(encrypted.Len()),0,int64(len(original)),key);e!=nil||!bytes.Equal(out.Bytes(),original){t.Fatal("full mismatch",e)}
 tampered:=append([]byte(nil),encrypted.Bytes()...);tampered[HeaderSize+5]^=1
 out.Reset();if e=DecryptRange(&out,bytes.NewReader(tampered),int64(len(tampered)),0,10,key);e==nil||out.Len()!=0{t.Fatal("accepted tampered block")}
 wrong,_:=NewKey();if e=DecryptRange(&out,bytes.NewReader(encrypted.Bytes()),int64(encrypted.Len()),0,10,wrong);e==nil{t.Fatal("accepted wrong key")}
}
