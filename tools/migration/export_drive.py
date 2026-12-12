#!/usr/bin/env python3
"""Read-only Google Drive export. No Google credentials are written to the export."""
import argparse
import hashlib
import json
import mimetypes
import os
from pathlib import Path
import re
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
import urllib.error
import urllib.parse
import urllib.request

ID = re.compile(r"^[A-Za-z0-9_-]{1,256}$")
FOLDER = "application/vnd.google-apps.folder"
SHORTCUT = "application/vnd.google-apps.shortcut"
FIELDS = "id,name,mimeType,size,md5Checksum,modifiedTime,createdTime,parents,owners(emailAddress),properties,appProperties,trashed,shortcutDetails"
API = "https://www.googleapis.com/drive/v3"

def check_id(value):
    if not isinstance(value, str) or not ID.fullmatch(value):
        raise ValueError("Invalid Drive ID")
    return value

def atomic_json(path, data):
    tmp = path.with_suffix(".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.flush()
        os.fsync(f.fileno())
    tmp.replace(path)

def checksums(path):
    sha, md5, size = hashlib.sha256(), hashlib.md5(), 0
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            sha.update(chunk)
            md5.update(chunk)
            size += len(chunk)
    return sha.hexdigest(), md5.hexdigest(), size

def revision(meta):
    return tuple(meta.get(k) for k in ("id", "size", "md5Checksum", "modifiedTime", "trashed"))

def referenced_assets(snapshot):
    refs = set()
    for track in snapshot.get("tracks", {}).values():
        if isinstance(track, dict) and track.get("c"):
            refs.add(check_id(track["c"]))
    for fields in snapshot.get("edits", {}).values():
        if not isinstance(fields, dict):
            continue
        for key in ("cv", "av", "bn"):
            if fields.get(key):
                refs.add(check_id(fields[key]))
    return refs

def kind_of(meta, indexed, assets):
    fid = meta["id"]
    mime = meta.get("mimeType", "")
    ext = Path(meta.get("name", "")).suffix.lower()
    if fid in indexed or mime.startswith("audio/") or ext in {".mp3",".flac",".ogg",".opus",".m4a",".wav",".aac",".alac",".aiff",".ape",".wma"}:
        return "audio"
    if fid in assets or mime.startswith("image/"):
        return "image"
    return "aux"

class Credential:
    def __init__(self, path):
        if os.name == "posix" and path.stat().st_mode & 0o077:
            raise ValueError("Credential files must be mode 0600")
        self.data = json.loads(path.read_text(encoding="utf-8"))
        self.token = self.data.get("access_token") or self.data.get("token")
        self.expiry = 0 if self.data.get("refresh_token") else float("inf")
        self.lock = threading.Lock()
    def access(self, force=False):
        with self.lock:
            return self._access(force)
    def _access(self, force=False):
        if self.token and not force and time.time() < self.expiry - 30:
            return self.token
        if not self.data.get("refresh_token"):
            return self.token
        params = {k:self.data[k] for k in ("client_id","refresh_token") if k in self.data}
        if self.data.get("client_secret"):
            params["client_secret"] = self.data["client_secret"]
        params["grant_type"] = "refresh_token"
        req = urllib.request.Request("https://oauth2.googleapis.com/token", urllib.parse.urlencode(params).encode())
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = json.load(resp)
        self.token = body["access_token"]
        self.expiry = time.time() + int(body.get("expires_in", 3600))
        return self.token

class Drive:
    def __init__(self, credentials):
        self.credentials = credentials
    def open(self, path, params=None):
        url = API + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        last = None
        for cred in self.credentials:
            refreshed = False
            for retry in range(6):
                try:
                    token = cred.access()
                    if not token:
                        break
                    req = urllib.request.Request(url, headers={"Authorization":"Bearer "+token, "Accept-Encoding":"identity"})
                    return urllib.request.urlopen(req, timeout=60)
                except urllib.error.HTTPError as e:
                    last = e.code
                    if e.code == 401 and not refreshed and cred.data.get("refresh_token"):
                        refreshed = True
                        cred.access(force=True)
                        continue
                    if e.code in (403, 404):
                        # 403 can also be quota/rate limiting; retry if Drive says so.
                        try:
                            detail = json.loads(e.read(65536))
                            reasons = {x.get("reason") for x in detail.get("error", {}).get("errors", [])}
                        except (ValueError, AttributeError):
                            reasons = set()
                        if not reasons.intersection({"rateLimitExceeded","userRateLimitExceeded","downloadQuotaExceeded"}):
                            break
                    elif e.code == 401:
                        break
                    elif e.code not in (429, 500, 502, 503, 504):
                        raise RuntimeError("Drive request rejected: HTTP %s" % e.code) from None
                except (TimeoutError, urllib.error.URLError):
                    last = "network"
                time.sleep(min(2 ** retry, 30))
        raise RuntimeError("No credential could read requested resource: %s" % last)
    def meta(self, fid):
        with self.open("/files/"+check_id(fid), {"fields":FIELDS,"supportsAllDrives":"true"}) as resp:
            return json.load(resp)
    def children(self, fid):
        params = {"q":"'"+check_id(fid)+"' in parents and trashed=false", "fields":"nextPageToken,incompleteSearch,files("+FIELDS+")", "pageSize":"1000", "supportsAllDrives":"true","includeItemsFromAllDrives":"true"}
        while True:
            # Combine listings from all credentials at caller level when access differs.
            with self.open("/files", params) as resp:
                data = json.load(resp)
            if data.get("incompleteSearch"):
                raise RuntimeError("Drive returned incomplete listing")
            yield from data.get("files", [])
            token = data.get("nextPageToken")
            if not token:
                break
            params["pageToken"] = token
    def export_file(self, fid, directory, previous=None):
        fid = check_id(fid)
        meta = self.meta(fid)
        if meta.get("trashed") or meta.get("mimeType","").startswith("application/vnd.google-apps."):
            raise RuntimeError("Trashed or non-binary Drive object")
        expected = int(meta.get("size", 0) or 0)
        if expected == 0 and str(meta.get("size")) == "0":
            # Empty Drive file: nothing to download, but it is part of the library (metadata only).
            (directory / fid).write_bytes(b"")
            return {"id":fid,"sha256":hashlib.sha256(b"").hexdigest(),"size":0,"metadata":meta}
        if expected <= 0:
            raise RuntimeError("Unknown-size Drive object; review manually")
        target = directory / fid
        if target.is_file() and previous and revision(meta) == revision(previous.get("metadata", {})):
            sha, md5, size = checksums(target)
            if sha == previous.get("sha256") and size == expected and (not meta.get("md5Checksum") or md5 == meta["md5Checksum"]):
                return {"id":fid,"sha256":sha,"size":size,"metadata":meta}
        tmp = directory / (fid+".partial")
        with self.open("/files/"+fid, {"alt":"media","supportsAllDrives":"true"}) as resp, tmp.open("wb") as out:
            while True:
                block = resp.read(1024*1024)
                if not block:
                    break
                out.write(block)
            out.flush()
            os.fsync(out.fileno())
        sha, md5, size = checksums(tmp)
        if size != expected or (meta.get("md5Checksum") and md5 != meta["md5Checksum"]):
            raise RuntimeError("Source size/MD5 mismatch")
        if revision(self.meta(fid)) != revision(meta):
            raise RuntimeError("Source changed during copy; repeat export")
        tmp.replace(target)
        return {"id":fid,"sha256":sha,"size":size,"metadata":meta}

def walk(drive, roots, errors, inventory):
    stack = list(roots)
    seen = set()
    while stack:
        fid = stack.pop()
        if fid in seen:
            continue
        seen.add(fid)
        any_listing = False
        for cred in drive.credentials:
            try:
                single = Drive([cred])
                if single.meta(fid).get("mimeType") != FOLDER:
                    raise RuntimeError("Not a readable folder")
                children = list(single.children(fid))
                any_listing = True
                for item in children:
                    item_id = check_id(item["id"])
                    inventory[item_id] = item
                    mime = item.get("mimeType")
                    if mime == FOLDER:
                        stack.append(item_id)
                    elif mime == SHORTCUT:
                        # Keep shortcut metadata; follow its target (including folders).
                        target = item.get("shortcutDetails",{}).get("targetId")
                        if target:
                            t = drive.meta(check_id(target))
                            inventory[t["id"]] = t
                            if t.get("mimeType") == FOLDER:
                                stack.append(t["id"])
            except (RuntimeError, ValueError, OSError) as exc:
                # A different account may have access. Exact indexed IDs are checked below.
                print("Listing failed for one credential:", fid, type(exc).__name__, file=sys.stderr)
        if not any_listing:
            errors[fid] = "folder inaccessible"

def run(args):
    os.umask(0o077)
    root = Path(args.out).resolve()
    root.mkdir(parents=True, exist_ok=True)
    objects = root / "objects"
    objects.mkdir(exist_ok=True)
    path = root / "manifest.json"
    previous = {}
    if path.exists():
        old = json.loads(path.read_text(encoding="utf-8"))
        if old.get("libraryId") != args.library:
            raise ValueError("Output directory belongs to another library")
        previous = {f["id"]:f for f in old.get("files",[])}
    drive = Drive([Credential(Path(p)) for p in args.credentials])
    errors, inventory, files = {}, {}, {}
    lib_id = check_id(args.library)
    # Mark old manifest incomplete immediately, so a failed repeat can't be imported.
    def checkpoint(complete=False):
        atomic_json(path, {"version":1,"complete":complete,"libraryId":lib_id,
            "files":list(files.values()),"inventory":inventory,"errors":errors})
    # Preserve previous successful objects for resumability even after interruption.
    files.update(previous)
    checkpoint()
    lib = drive.export_file(lib_id, objects, previous.get(lib_id))
    snapshot = json.loads((objects / lib_id).read_text(encoding="utf-8"))
    indexed = set(snapshot["tracks"])
    for fid in indexed:
        check_id(fid)
    assets = referenced_assets(snapshot)
    roots = {check_id(args.hub), *(check_id(p) for p in args.extra_folder)}
    roots.update(check_id(s["id"]) for s in snapshot.get("sources", []))
    walk(drive, roots, errors, inventory)
    required = indexed | assets | {lib_id}
    desired = required | {fid for fid, m in inventory.items() if not m.get("mimeType","").startswith("application/vnd.google-apps.")}
    files = {k:v for k,v in files.items() if k in desired}
    checkpoint()
    lock = threading.Lock()
    done = [0]
    def one(fid):
        try:
            f = lib if fid == lib_id else drive.export_file(fid, objects, previous.get(fid))
            meta = f["metadata"]
            f["kind"] = "aux" if fid == lib_id else kind_of(meta,indexed,assets)
            f["contentType"] = mimetypes.guess_type(meta.get("name",""))[0] or meta.get("mimeType") or "application/octet-stream"
            with lock:
                files[fid] = f
                errors.pop(fid,None)
        except (OSError, RuntimeError, ValueError) as exc:
            with lock:
                files.pop(fid,None)
                errors[fid] = str(exc)
        with lock:
            done[0] += 1
            if done[0] % 20 == 0:
                checkpoint()
                print("progress:", done[0], "/", len(desired), flush=True)
    # Drive throttles a single stream; a few parallel downloads use the line better.
    with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        list(pool.map(one, sorted(desired)))
    if revision(drive.meta(lib_id)) != revision(lib["metadata"]):
        errors[lib_id] = "library changed during export"
    missing = required - set(files)
    for fid in missing:
        errors.setdefault(fid, "required asset missing")
    checkpoint(not errors and not missing)
    print("Exported:", len(files), "errors:", len(errors), "bytes:", sum(f["size"] for f in files.values()))
    return 0 if not errors and not missing else 2

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", required=True, help="exact library.json Drive File ID")
    parser.add_argument("--hub", required=True, help="shared folder Drive ID")
    parser.add_argument("--extra-folder", action="append", default=[], help="additional cave-data/source folder ID")
    parser.add_argument("--credentials", action="append", required=True, help="0600 JSON with access_token or Google authorized-user refresh credentials; repeat per owner")
    parser.add_argument("--out", required=True)
    parser.add_argument("--workers", type=int, default=4, help="parallel downloads (default 4)")
    args = parser.parse_args()
    try:
        return run(args)
    except (OSError, ValueError, RuntimeError, KeyError) as exc:
        # Never print token responses/credential contents.
        print("Export aborted:", type(exc).__name__, file=sys.stderr)
        return 2

if __name__ == "__main__":
    sys.exit(main())
