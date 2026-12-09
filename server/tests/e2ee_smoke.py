#!/usr/bin/env python3
"""Exercise strict storage, sealed migration and HTTP with a fresh disposable DB."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import tempfile
import time
import urllib.request
import urllib.error

def call(method, path, body=None, token=None, headers=None, status=200):
    h = dict(headers or {})
    if token: h["Authorization"] = "Bearer " + token
    if isinstance(body, dict):
        h["Content-Type"] = "application/json"
        body = json.dumps(body).encode()
    r = urllib.request.Request("http://127.0.0.1:8081" + path, data=body, headers=h, method=method)
    try: resp = urllib.request.urlopen(r, timeout=15)
    except urllib.error.HTTPError as e: resp = e
    with resp:
        data = resp.read()
        assert resp.code == status, (method, path, resp.code, status, data[:200])
        return data, resp.headers

def j(*args, **kwargs):
    return json.loads(call(*args, **kwargs)[0])

def main():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        os.environ["CAVEY_STORAGE"] = str(p/"data")
        os.environ["CAVEY_LISTEN"] = ":8081"
        src = p/"source"
        (src/"objects").mkdir(parents=True)
        marker = "Private title should never be on VPS"
        audio = bytes(range(256))*2048
        snapshot = {"v":1,"sources":[],"tracks":{"old-track":{"t":marker,"sz":len(audio)}},"playlists":[],"likes":{},"edits":{}}
        files = []
        for id, kind, contents in [("catalog","aux",json.dumps(snapshot).encode()),("old-track","audio",audio),
                                    ("history","aux",b"private history marker")]:
            (src/"objects"/id).write_bytes(contents)
            files.append({"id":id,"kind":kind,"size":len(contents),"sha256":hashlib.sha256(contents).hexdigest(),
                          "contentType":"application/octet-stream","metadata":{"name":marker}})
        manifest = {"version":1,"complete":True,"libraryId":"catalog","files":files,"inventory":{"secret":marker}}
        source_manifest = src/"manifest.json"
        source_manifest.write_text(json.dumps(manifest))
        key = p/"key"
        sealed = p/"sealed"
        subprocess.run(["/tmp/cavey-seal","keygen",str(key)],check=True)
        subprocess.run(["/tmp/cavey-seal","seal-export",str(key),str(source_manifest),str(sealed)],check=True)
        subprocess.run(["/tmp/cavey-seal","verify-export",str(key),str(sealed/"manifest.json")],check=True)
        recovered=p/"recovered"
        subprocess.run(["/tmp/cavey-seal","unseal-export",str(key),str(sealed/"manifest.json"),str(recovered)],check=True)
        assert (recovered/"manifest.json").read_bytes()==source_manifest.read_bytes()
        for f in files:
            assert (recovered/"objects"/f["id"]).read_bytes()==(src/"objects"/f["id"]).read_bytes()
        code=p/"join"
        subprocess.run(["/tmp/cavey-seal","join-code",str(key),str(sealed/"manifest.json"),str(code)],check=True)
        assert code.read_text().startswith("CAVEYJOIN1:")
        wrong=p/"wrong"
        subprocess.run(["/tmp/cavey-seal","keygen",str(wrong)],check=True)
        assert subprocess.run(["/tmp/cavey-seal","verify-export",str(wrong),str(sealed/"manifest.json")],capture_output=True).returncode!=0
        bad=sealed/"objects"/"old-track"
        original_ct=bad.read_bytes()
        tampered=bytearray(original_ct);tampered[40]^=1;bad.write_bytes(tampered)
        assert subprocess.run(["/tmp/cavey-seal","verify-export",str(key),str(sealed/"manifest.json")],capture_output=True).returncode!=0
        bad.write_bytes(original_ct)
        public_manifest = (sealed/"manifest.json").read_text()
        imported_bytes=sum(f["size"] for f in json.loads(public_manifest)["files"])
        quota=imported_bytes+2*len(audio)+100000
        os.environ["CAVEY_STORAGE_LIMIT_BYTES"]=str(quota)
        assert marker not in public_manifest and "inventory" not in public_manifest
        assert hashlib.sha256(audio).hexdigest() not in public_manifest
        assert key.read_text().strip() not in public_manifest
        assert subprocess.run(["/tmp/cavey","import-legacy",str(source_manifest)],capture_output=True).returncode != 0
        subprocess.run(["/tmp/cavey","import-legacy",str(sealed/"manifest.json")],check=True)
        subprocess.run(["/tmp/cavey","user-create","owner","owner@example.net","owner"],input=b"ci-only-long-password\n",check=True)
        proc = subprocess.Popen(["/tmp/cavey","serve"])
        try:
            for i in range(50):
                try:
                    call("GET","/healthz"); break
                except (OSError, urllib.error.URLError): time.sleep(.2)
            auth = j("POST","/v1/auth/login",{"identifier":"owner","password":"ci-only-long-password"})
            t = auth["accessToken"]
            assert j("GET","/v1/security",token=t)["e2eeRequired"]
            assert j("GET","/v1/storage",token=t)=={"usedBytes":imported_bytes,"reservedBytes":0,"limitBytes":quota}
            data = j("GET","/v1/library",token=t)["snapshot"]
            assert marker not in json.dumps(data)
            assert data["e2eeCatalogId"] == "catalog"
            assert data["e2eeIndexId"] == json.loads(public_manifest)["indexId"]
            assert data["tracks"]["old-track"]["sz"] == len(audio)
            ct = (sealed/"objects"/"old-track").read_bytes()
            assert ct[:8] == b"CAVEY02!" and ct != audio
            result,h = call("GET","/v1/media/old-track",token=t,headers={"Range":"bytes=35-150"},status=206)
            assert result == ct[35:151]
            assert h["Content-Range"] == "bytes 35-150/"+str(len(ct))
            assert j("GET","/v1/media/old-track/info",token=t)["sha256"] == hashlib.sha256(ct).hexdigest()
            call("GET","/v1/media/catalog",status=401)
            result,_=call("GET","/v1/media/catalog",token=t)
            assert result == (sealed/"objects"/"catalog").read_bytes()
            call("POST","/v1/library/ops",{"id":"x","op":{"op":"like","id":"old-track","on":True}},token=t,status=409)
            call("POST","/v1/uploads",{"size":len(audio),"sha256":hashlib.sha256(audio).hexdigest(),"kind":"audio",
                 "contentType":"audio/flac","metadata":{"t":marker}},token=t,status=400)
            import base64
            new_id="0123456789abcdef0123456789abcdef"
            clear = p/"new"; clear.write_bytes(audio)
            encrypted = p/"new.ct"
            meta = p/"meta"
            encrypted_meta=p/"meta.ct"
            subprocess.run(["/tmp/cavey-seal","seal-object",str(key),new_id,str(clear),str(encrypted)],check=True)
            new_ct=encrypted.read_bytes()
            meta.write_text(json.dumps({"audio":{"id":new_id,"sha256":hashlib.sha256(new_ct).hexdigest(),
                "size":len(new_ct),"header":new_ct[:36].hex(),"kind":"audio"},"tags":{"t":marker}}))
            subprocess.run(["/tmp/cavey-seal","seal-object",str(key),new_id+"/meta",str(meta),str(encrypted_meta)],check=True)
            new_meta=base64.b64encode(encrypted_meta.read_bytes()).decode()
            b={"objectId":new_id,"size":len(new_ct),"sha256":hashlib.sha256(new_ct).hexdigest(),
               "kind":"audio","contentType":"application/octet-stream","metadata":{"e2ee":True,"e2eeTrack":new_meta}}
            call("POST","/v1/uploads",{**b,"objectId":"e"*32,"size":quota},token=t,status=507)
            assert j("POST","/v1/uploads",b,token=t,status=201)["id"]==new_id
            assert j("GET","/v1/storage",token=t)["reservedBytes"]==len(new_ct)
            call("PATCH","/v1/uploads/"+new_id,new_ct,token=t,headers={"Upload-Offset":"0"},status=204)
            j("POST","/v1/uploads/"+new_id+"/complete",token=t,status=201)
            assert j("GET","/v1/storage",token=t)=={"usedBytes":imported_bytes+len(new_ct),"reservedBytes":0,"limitBytes":quota}
            image_id="f"*32
            image_src=p/"image.png"
            image_src.write_bytes(b"\x89PNG\r\n\x1a\n"+b"test image bytes")
            image_ct=p/"image.ct"
            subprocess.run(["/tmp/cavey-seal","seal-object",str(key),image_id,str(image_src),str(image_ct)],check=True)
            image=image_ct.read_bytes()
            image_hash=hashlib.sha256(image).hexdigest()
            j("POST","/v1/uploads",{"objectId":image_id,"size":len(image),"sha256":image_hash,
                 "kind":"image","contentType":"application/octet-stream","metadata":{"e2ee":True}},token=t,status=201)
            call("PATCH","/v1/uploads/"+image_id,image,token=t,headers={"Upload-Offset":"0"},status=204)
            j("POST","/v1/uploads/"+image_id+"/complete",token=t,status=201)
            assert j("GET","/v1/media/"+image_id+"/info",token=t)["kind"]=="image"
            assert call("GET","/v1/media/"+image_id,token=t)[0]==image
            assert image_id not in j("GET","/v1/library",token=t)["snapshot"]["tracks"]
            s=j("GET","/v1/library",token=t)["snapshot"]["tracks"][new_id]
            assert s["sz"]==len(audio) and s["e2eeTrack"]==new_meta and s["t"]==""
            d,_=call("GET","/v1/media/"+new_id,token=t)
            assert d==new_ct and marker.encode() not in d
            assert subprocess.run(["/tmp/cavey","user-create","other","-","member"],input=b"ci-only-long-password\n",
                 env={**os.environ,"CAVEY_E2EE_REQUIRED":"false"},capture_output=True).returncode!=0
            zero="0"*64
            assert j("GET","/v1/e2ee/journal?after=0",token=t)=={"head":0,"hash":zero,"entries":[]}
            call("GET","/v1/e2ee/journal?after=0",status=401)
            opid="a"*32
            opclear=p/"operation";opclear.write_text(json.dumps({"v":1,"seq":1,"previous":zero,
                "op":{"op":"like","oid":opid,"id":"old-track","email":"owner@example.net","on":True}}))
            # The server cannot decrypt even a structurally valid envelope.
            # Seal via a valid local ID for structural tests (Dart tests verify domain binding).
            opsealed=p/"operation.ct"
            subprocess.run(["/tmp/cavey-seal","seal-object",str(key),opid,str(opclear),str(opsealed)],check=True)
            blob=base64.b64encode(opsealed.read_bytes()).decode()
            op={"id":opid,"base":0,"previous":zero,"ciphertext":blob}
            committed=j("POST","/v1/e2ee/journal",op,token=t,status=201)
            assert committed["seq"]==1 and committed["hash"]==hashlib.sha256(opsealed.read_bytes()).hexdigest()
            assert j("POST","/v1/e2ee/journal",op,token=t)==committed
            call("POST","/v1/e2ee/journal",{**op,"id":"b"*32},token=t,status=409)
            call("POST","/v1/e2ee/journal",{**op,"base":1},token=t,status=409)
            call("POST","/v1/e2ee/journal",{**op,"id":"b"*32,"base":1,"previous":committed["hash"],"ciphertext":"plaintext"},token=t,status=400)
            assert j("GET","/v1/e2ee/journal?after=0",token=t)["entries"]==[committed]
            assert j("GET","/v1/e2ee/journal?after=1",token=t)["entries"]==[]
            call("GET","/v1/e2ee/journal?after=2",token=t,status=409)
            subprocess.run(["/tmp/cavey","user-create","guest","-","member"],input=b"ci-only-long-password\n",check=True)
            guest=j("POST","/v1/auth/login",{"identifier":"guest","password":"ci-only-long-password"})["accessToken"]
            call("GET","/v1/e2ee/presence",status=401)
            call("PUT","/v1/e2ee/presence",{"ciphertext":"plaintext"},token=t,status=400)
            j("PUT","/v1/e2ee/presence",{"ciphertext":new_meta},token=t)
            call("PUT","/v1/e2ee/presence",{"ciphertext":new_meta},token=t,status=429)
            peers=j("GET","/v1/e2ee/presence",token=guest)["entries"]
            assert len(peers)==1 and peers[0]["ciphertext"]==new_meta and marker not in json.dumps(peers)
            room="c"*32
            path="/v1/e2ee/jam/"+room
            call("POST",path,{"base":0,"ciphertext":"plaintext"},token=t,status=400)
            created=j("POST",path,{"base":0,"ciphertext":new_meta},token=t,status=201)
            assert created["seq"]==1 and created["ciphertext"]==new_meta
            assert j("POST",path,{"base":0,"ciphertext":new_meta},token=t)["seq"]==1
            call("POST","/v1/e2ee/jam/"+"d"*32,{"base":0,"ciphertext":new_meta},token=t,status=409)
            call("GET",path,status=401)
            assert j("GET",path,token=guest)["seq"]==1
            call("PUT",path,{"base":1,"ciphertext":blob},token=guest,status=403)
            call("DELETE",path,token=guest,status=404)
            time.sleep(.6)
            updated=j("PUT",path,{"base":1,"ciphertext":blob},token=t)
            assert updated["seq"]==2 and updated["ciphertext"]==blob
            assert j("PUT",path,{"base":1,"ciphertext":blob},token=t)["seq"]==2
            call("PUT",path,{"base":1,"ciphertext":new_meta},token=t,status=409)
            call("DELETE",path,token=t,status=204)
            call("GET",path,token=guest,status=404)
            print("Encrypted migration, storage, journal, presence and Jam smoke passed")
        finally:
            proc.terminate(); proc.wait(timeout=50)
        subprocess.run(["/tmp/cavey","storage-verify"],check=True)
        path=p/"data"/"objects"/image_hash[:2]/image_hash
        saved=path.read_bytes();path.write_bytes(saved[:-1]+bytes([saved[-1]^1]))
        assert subprocess.run(["/tmp/cavey","storage-verify"],capture_output=True).returncode!=0
        path.write_bytes(saved)
        # Rehearse a full PostgreSQL + immutable media restore on a fresh DB.
        # CI supplies the disposable postgres service container, never production.
        container=os.environ.get("CAVEY_TEST_POSTGRES_CONTAINER")
        if container:
            dump=p/"db.dump"
            with dump.open("wb") as out:
                subprocess.run(["docker","exec",container,"pg_dump","-U","cavey","-d","cavey_encrypted_ci","-Fc","--no-owner","--no-acl"],stdout=out,check=True)
            restored=p/"restored-media"
            shutil.copytree(p/"data",restored)
            subprocess.run(["docker","exec",container,"createdb","-U","cavey","cavey_restored_ci"],check=True)
            with dump.open("rb") as src:
                subprocess.run(["docker","exec","-i",container,"pg_restore","-U","cavey","-d","cavey_restored_ci","--exit-on-error","--no-owner","--no-acl"],stdin=src,check=True)
            env={**os.environ,"DATABASE_URL":os.environ["DATABASE_URL"].replace("/cavey_encrypted_ci","/cavey_restored_ci"),
                 "CAVEY_STORAGE":str(restored)}
            subprocess.run(["/tmp/cavey","storage-verify"],env=env,check=True)
            proc=subprocess.Popen(["/tmp/cavey","serve"],env=env)
            try:
                for i in range(50):
                    try:
                        call("GET","/healthz");break
                    except (OSError,urllib.error.URLError):time.sleep(.2)
                restored_token=j("POST","/v1/auth/login",{"identifier":"owner","password":"ci-only-long-password"})["accessToken"]
                assert call("GET","/v1/media/"+new_id,token=restored_token)[0]==new_ct
                assert call("GET","/v1/media/"+image_id,token=restored_token)[0]==image
                assert j("GET","/v1/e2ee/journal?after=0",token=restored_token)["entries"]==[committed]
                print("Fresh DB and media restore smoke passed")
            finally:
                proc.terminate();proc.wait(timeout=50)

if __name__=="__main__": main()
