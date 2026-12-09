package main
import (
 "testing"
)
func TestPassword(t *testing.T){
 a,b:=passwordHash("long-private-password"),passwordHash("long-private-password")
 if a==b||!verifyPassword("long-private-password",a)||verifyPassword("incorrect",a)||verifyPassword("x","bad"){t.Fatal("password verification")}
}
func TestIdentityAndOperations(t *testing.T){
 d:=doc{"tracks":map[string]any{"old":doc{"by":"a@example.net"}},"playlists":[]any{}}
 u:=user{Username:"a",Email:"a@example.net",Role:"member"}
 if e:=apply(d,doc{"op":"like","id":"old","email":"spoof","on":true},u);e!=nil{t.Fatal(e)}
 if !contains(arr(obj(d,"likes")["old"]),"a@example.net")||contains(arr(obj(d,"likes")["old"]),"spoof"){t.Fatal("spoofed actor")}
 if e:=apply(d,doc{"op":"createPlaylist","playlist":map[string]any{"id":"p","name":"Test","by":"spoof"}},u);e!=nil{t.Fatal(e)}
 if e:=apply(d,doc{"op":"addToPlaylist","id":"p","items":[]any{"old","old"}},u);e!=nil{t.Fatal(e)}
 p:=asDoc(arr(d["playlists"])[0]);if len(arr(p["items"]))!=1||str(p["by"])!=u.Email{t.Fatal("invalid playlist")}
 if e:=apply(d,doc{"op":"deletePlaylist","id":"p"},user{Username:"other",Role:"member"});e==nil{t.Fatal("foreign deletion")}
}
