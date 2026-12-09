package cryptoformat
import("bytes";"testing";"encoding/hex")
func TestV2RoundTrip(t *testing.T){
 key:=bytes.Repeat([]byte{7},32);src:=bytes.Repeat([]byte{1,2,3,4,5},120000);var ct,out bytes.Buffer
 if e:=EncryptV2(&ct,bytes.NewReader(src),int64(len(src)),key,"id1");e!=nil{t.Fatal(e)}
 if e:=DecryptV2Range(&out,bytes.NewReader(ct.Bytes()),int64(ct.Len()),ChunkSize-12,ChunkSize+42,key,"id1");e!=nil||!bytes.Equal(out.Bytes(),src[ChunkSize-12:ChunkSize+42]){t.Fatal("range",e)}
 out.Reset();if e:=DecryptV2Range(&out,bytes.NewReader(ct.Bytes()),int64(ct.Len()),0,12,key,"id2");e==nil||out.Len()!=0{t.Fatal("object substitution")}
 ct.Bytes()[V2HeaderSize+3]^=1
 if e:=DecryptV2Range(&out,bytes.NewReader(ct.Bytes()),int64(ct.Len()),0,12,key,"id1");e==nil||out.Len()!=0{t.Fatal("tamper accepted")}
}
func TestV2Vector(t *testing.T){
 root,_:=hex.DecodeString("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
 raw,_:=hex.DecodeString("434156455930322100040000000000000000000f000102030405060708090a0b0c0d0e0fdeab09f7c392b66f39edcc63d7831b060bef850b4d176472af3cbaed4b0fa8")
 var out bytes.Buffer
 if e:=DecryptV2Range(&out,bytes.NewReader(raw),int64(len(raw)),0,15,root,"fixture");e!=nil||out.String()!="Cavey lossless!"{t.Fatal("interop",e)}
}
