package main

import (
 "context"
 "encoding/json"
 "errors"
 "net/http"
 "strconv"
 "strings"
 "time"

 "github.com/jackc/pgx/v5"
)
type doc = map[string]any
func asDoc(v any) doc { m,_:=v.(map[string]any);return m }
func str(v any) string { s,_:=v.(string);return s }
func arr(v any) []any { a,_:=v.([]any);return a }
func obj(d doc,k string) doc { if m:=asDoc(d[k]);m!=nil{return m};m:=map[string]any{};d[k]=m;return m }
func contains(a []any,s string)bool{for _,v:=range a{if str(v)==s{return true}};return false}
func remove(a []any,s string)[]any{out:=[]any{};for _,v:=range a{if str(v)!=s{out=append(out,v)}};return out}
func resolve(d doc,id string)string{m:=asDoc(d["merged"]);seen:=map[string]bool{};for i:=0;i<100;i++{if seen[id]{return ""};seen[id]=true;n:=str(m[id]);if n==""||n==id{return id};id=n};return ""}
func allowed(u user,owner string)bool{return u.Role=="owner"||u.Role=="admin"||u.identity()==owner}
func(s *server) operation(w http.ResponseWriter,r *http.Request,u user){
 if s.strictE2EE{problem(w,409,"encrypted_sync_not_available");return}
 var body struct{ID string `json:"id"`; Op doc `json:"op"`}
 if !readJSON(w,r,&body){return};if !objectRE.MatchString(body.ID)||body.Op==nil{problem(w,400,"invalid_operation");return}
 ctx:=r.Context();tx,e:=s.db.Begin(ctx);if e!=nil{fail(w,e);return};defer tx.Rollback(ctx)
 rev,d,e:=lockLibrary(ctx,tx);if e!=nil{fail(w,e);return}
 var prior int64;e=tx.QueryRow(ctx,"SELECT revision FROM cavey_changes WHERE user_id=$1 AND op_id=$2",u.ID,body.ID).Scan(&prior)
 if e==nil{reply(w,200,map[string]any{"revision":prior,"duplicate":true});return};if !errors.Is(e,pgx.ErrNoRows){fail(w,e);return}
 if err:=apply(d,body.Op,u);err!=nil{problem(w,400,err.Error());return}
 event:=doc{"type":"library.changed","operation":body.Op,"actor":u.identity()}
 rev,e=saveLibrary(ctx,tx,rev,d,u.ID,body.ID,event);if e!=nil{fail(w,e);return}
 if e=tx.Commit(ctx);e!=nil{fail(w,e);return};reply(w,200,map[string]any{"revision":rev})
}
func lockLibrary(ctx context.Context,tx pgx.Tx)(int64,doc,error){
 var rev int64;var raw []byte;var d doc
 e:=tx.QueryRow(ctx,"SELECT revision,snapshot FROM cavey_library WHERE id=1 FOR UPDATE").Scan(&rev,&raw);if e!=nil{return 0,nil,e}
 e=json.Unmarshal(raw,&d);return rev,d,e
}
func saveLibrary(ctx context.Context,tx pgx.Tx,rev int64,d doc,uid,oid string,event doc)(int64,error){
 rev++;raw,e:=json.Marshal(d);if e!=nil{return 0,e}
 if _,e=tx.Exec(ctx,"UPDATE cavey_library SET revision=$1,snapshot=$2 WHERE id=1",rev,raw);e!=nil{return 0,e}
 ev,e:=json.Marshal(event);if e!=nil{return 0,e}
 var userID,opID any;if uid!=""{userID=uid};if oid!=""{opID=oid}
 _,e=tx.Exec(ctx,"INSERT INTO cavey_changes(revision,user_id,op_id,event) VALUES($1,$2,$3,$4)",rev,userID,opID,ev);return rev,e
}
func apply(d,op doc,u user)error{
 bad:=errors.New("invalid_operation");id:=str(op["id"]);kind:=str(op["op"])
 tracks:=obj(d,"tracks");playlists:=arr(d["playlists"]);who:=u.identity()
 find:=func(id string)(doc,int){for i,v:=range playlists{p:=asDoc(v);if str(p["id"])==id{return p,i}};return nil,-1}
 validTrack:=func(id string)string{id=resolve(d,id);if tracks[id]==nil{return ""};return id}
 switch kind{
 case "like":
  id=validTrack(id);on,ok:=op["on"].(bool);if id==""||!ok{return bad}
  likes:=obj(d,"likes");lt:=obj(d,"lt");a:=arr(likes[id]);if on{if !contains(a,who){a=append(a,who);lt[id+"|"+who]=time.Now().UnixMilli()}}else{a=remove(a,who);delete(lt,id+"|"+who)}
  if len(a)==0{delete(likes,id)}else{likes[id]=a};op["email"]=who;op["id"]=id
 case "createPlaylist":
  p:=asDoc(op["playlist"]);pid:=str(p["id"]);name:=strings.TrimSpace(str(p["name"]));if !objectRE.MatchString(pid)||name==""||len(name)>512{return bad};if existing,_:=find(pid);existing!=nil{return bad}
  items:=[]any{};for _,v:=range arr(p["items"]){t:=validTrack(str(v));if t==""||len(items)>=1000{return bad};if !contains(items,t){items=append(items,t)}}
  newP:=doc{"id":pid,"name":name,"by":who,"at":time.Now().UnixMilli(),"items":items};d["playlists"]=append(playlists,newP);op["playlist"]=newP
 case "renamePlaylist","deletePlaylist","addToPlaylist","removeFromPlaylist","movePlaylistItem":
  p,idx:=find(id);if p==nil||!allowed(u,str(p["by"])){return errors.New("not_allowed_or_missing")}
  a:=arr(p["items"]);edits:=obj(obj(d,"edits"),"pl:"+id)
  switch kind {
  case "renamePlaylist": n:=strings.TrimSpace(str(op["name"]));if n==""||len(n)>512{return bad};p["name"]=n
  case "deletePlaylist":d["playlists"]=append(playlists[:idx],playlists[idx+1:]...);delete(obj(d,"edits"),"pl:"+id)
  case "addToPlaylist":
   list,ok:=op["items"].([]any);if !ok||len(list)>1000{return bad};for _,v:=range list{t:=validTrack(str(v));if t==""{return bad};if !contains(a,t){a=append(a,t);edits["t:"+t]=strconv.FormatInt(time.Now().UnixMilli(),10)}};p["items"]=a
  case "removeFromPlaylist":t:=resolve(d,str(op["track"]));if t==""{return bad};p["items"]=remove(remove(a,str(op["track"])),t);delete(edits,"t:"+t)
  case "movePlaylistItem":
   t:=resolve(d,str(op["track"]));if t==""||!contains(a,t){return bad};a=remove(a,t);pos:=0
   if op["after"]!=nil{after:=resolve(d,str(op["after"]));if !contains(a,after){return bad};for i,v:=range a{if str(v)==after{pos=i+1;break}}}
   a=append(a,nil);copy(a[pos+1:],a[pos:]);a[pos]=t;p["items"]=a
  }
 case "setPlaylistPublic":
  p,_:=find(id);on,ok:=op["on"].(bool);if p==nil||!ok||!allowed(u,str(p["by"])){return errors.New("not_allowed_or_missing")}
  value:="";if on{value="1"};obj(obj(d,"edits"),"pl:"+id)["pub"]=value
 case "editTrack":
  t:=asDoc(tracks[id]);if t==nil||!allowed(u,str(t["by"])){return errors.New("not_allowed_or_missing")}
  fields:=asDoc(op["fields"]);if len(fields)==0{return bad};allowedFields:=map[string]bool{"t":true,"a":true,"al":true,"aa":true,"y":true,"n":true,"dn":true}
  for k,v:=range fields{sv,ok:=v.(string);if !allowedFields[k]||!ok||len(sv)>2048{return bad};obj(obj(d,"edits"),id)[k]=sv}
 default:return errors.New("operation_not_supported")
 }
 return nil
}

 // Never send another user's private playlist in the compatibility snapshot.
 // Change notifications expose revisions only; callers reload their own projection.
func visibleSnapshot(d doc,u user)doc{
 edits:=obj(d,"edits");visible:=[]any{};hidden:=map[string]bool{}
 for _,v:=range arr(d["playlists"]){
  p:=asDoc(v);id,by:=str(p["id"]),str(p["by"])
  if by==""||by==u.identity()||str(asDoc(edits["pl:"+id])["pub"])=="1"{visible=append(visible,v)}else{hidden[id]=true;delete(edits,"pl:"+id)}
 }
 d["playlists"]=visible
 for k,v:=range edits{
  if !strings.HasPrefix(k,"u:")||k=="u:"+u.identity(){continue}
  m:=asDoc(v);for id:=range hidden{delete(m,"fp:"+id)}
  // Pins are personal settings; another person's pin order is unnecessary.
  delete(m,"pins")
 }
 // Old operation IDs are imported but not exposed to unrelated accounts.
 delete(d,"appliedOps")
 return d
}
