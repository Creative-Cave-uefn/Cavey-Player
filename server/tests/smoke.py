#!/usr/bin/env python3
"""CI-only smoke test against an isolated fresh database. Never run on production."""
import hashlib
import json
import os
import urllib.request
import urllib.error
BASE=os.environ.get("CAVEY_TEST_ORIGIN","http://127.0.0.1:8080")
def req(method,path,body=None,token=None,headers=None,expect=200):
    h=dict(headers or {})
    if token: h["Authorization"]="Bearer "+token
    if isinstance(body,dict):
        body=json.dumps(body).encode()
        h["Content-Type"]="application/json"
    r=urllib.request.Request(BASE+path,data=body,headers=h,method=method)
    try:
        f=urllib.request.urlopen(r,timeout=20)
    except urllib.error.HTTPError as e:
        f=e
    with f:
        data=f.read()
        assert f.status if hasattr(f,"status") else f.code
        status=f.code
        assert status==expect,(method,path,status,expect,data[:200])
        return data,f.headers
def j(method,path,body=None,token=None,expect=200):
    d,_=req(method,path,body,token,expect=expect)
    return json.loads(d)
password="ci-only-long-password"
a=j("POST","/v1/auth/login",{"identifier":"owner","password":password})
b=j("POST","/v1/auth/login",{"identifier":"member@example.net","password":password})
ta,tb=a["accessToken"],b["accessToken"]
assert j("GET","/v1/me",token=ta)["username"]=="owner"
req("GET","/v1/library",expect=401)
payload=bytes(range(256))*1024
sha=hashlib.sha256(payload).hexdigest()
up=j("POST","/v1/uploads",{"size":len(payload),"sha256":sha,"kind":"audio","contentType":"audio/flac","metadata":{"t":"CI fixture"}},ta,201)["id"]
path="/v1/uploads/"+up
req("PATCH",path,payload[:1024],ta,{"Upload-Offset":"0"},204)
_,h=req("HEAD",path,token=ta,expect=204)
assert h["Upload-Offset"]=="1024"
req("PATCH",path,payload[1024:],ta,{"Upload-Offset":"0"},409)
req("PATCH",path,payload[1024:],tb,{"Upload-Offset":"1024"},404)
req("PATCH",path,payload[1024:],ta,{"Upload-Offset":"1024"},204)
j("POST",path+"/complete",token=ta,expect=201)
j("POST",path+"/complete",token=ta)
d,h=req("GET","/v1/media/"+up,token=tb,headers={"Range":"bytes=7-39"},expect=206)
assert d==payload[7:40] and h["Content-Range"]=="bytes 7-39/"+str(len(payload))
d,_=req("GET","/v1/media/"+up,token=tb)
assert hashlib.sha256(d).hexdigest()==sha
req("GET","/v1/media/"+up,token=tb,headers={"Range":"bytes=999999999-"},expect=416)
body={"id":"ci-op-1","op":{"op":"like","id":up,"email":"spoof","on":True}}
one=j("POST","/v1/library/ops",body,tb)
two=j("POST","/v1/library/ops",body,tb)
assert one["revision"]==two["revision"] and two["duplicate"]
snapshot=j("GET","/v1/library",token=tb)["snapshot"]
assert snapshot["likes"][up]==["member@example.net"]
assert isinstance(next(s for s in snapshot["sources"] if s["id"]=="vps")["at"],int)
j("POST","/v1/library/ops",{"id":"ci-pl-1","op":{"op":"createPlaylist","playlist":{"id":"private1","name":"Secret","items":[up]}}},ta)
assert not j("GET","/v1/library",token=tb)["snapshot"]["playlists"]
own=j("GET","/v1/library",token=ta)["snapshot"]["playlists"][0]
assert isinstance(own["at"],int) and own["items"]==[up]
j("POST","/v1/library/ops",{"id":"ci-pl-2","op":{"op":"setPlaylistPublic","id":"private1","on":True}},ta)
assert j("GET","/v1/library",token=tb)["snapshot"]["playlists"][0]["id"]=="private1"
next=j("POST","/v1/auth/refresh",{"refreshToken":b["refreshToken"]})
req("GET","/v1/me",token=tb,expect=401)
req("POST","/v1/auth/refresh",{"refreshToken":b["refreshToken"]},expect=401)
req("POST","/v1/auth/logout",{"refreshToken":next["refreshToken"]},expect=204)
req("GET","/v1/me",token=next["accessToken"],expect=401)
print("VPS smoke test passed")
