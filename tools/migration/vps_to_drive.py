#!/usr/bin/env python3
"""Move the encrypted Cavey store from the VPS to Google Drive through the gateway.

Runs ON the VPS (python3, no packages). Reads cavey.db and blobs read-only; blobs are already
ciphertext, so no library key is needed. Safe to stop and rerun: finished objects are recorded in
STATE, and those changed on the VPS since then replace their earlier copy.

  IMPORT_KEY is read from stdin so it does not appear in the process list.
  vps_to_drive.py copy   GATEWAY DATA STATE     copy files (repeat until "left 0")
  vps_to_drive.py verify GATEWAY DATA STATE     compare size, SHA-256 and metadata of every object
  vps_to_drive.py users  GATEWAY DATA STATE     copy accounts and sign-ins (last step, server stopped)
"""
import concurrent.futures as cf
import datetime
import hashlib
import json
import os
import sqlite3
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

CHUNK = 8 * 1024 * 1024
DRIVE = os.environ.get("CAVEY_DRIVE", "https://www.googleapis.com/drive/v3")
WORKERS = 6


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a):
        return None


opener = urllib.request.build_opener(NoRedirect)


def http(method, url, data=None, headers=None, timeout=180):
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    try:
        with opener.open(req, timeout=timeout) as r:
            return r.status, dict((k.lower(), v) for k, v in r.headers.items()), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict((k.lower(), v) for k, v in e.headers.items()), e.read()


def gateway(url, body):
    for attempt in range(6):
        try:
            code, h, raw = http("POST", url, json.dumps(body).encode(), {"Content-Type": "text/plain"})
            while code in (301, 302, 303, 307, 308):
                code, h, raw = http("GET", h["location"])
            j = json.loads(raw)
            if j.get("ok"):
                return j
            if j.get("status") in (403, 400):
                sys.exit("gateway refused: %s" % j.get("error"))
        except (OSError, ValueError):
            pass
        time.sleep(2 ** attempt)
    raise RuntimeError("gateway unavailable")


def iso(ms):
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (ms % 1000)


def rows(data):
    db = sqlite3.connect("file:%s?mode=ro" % os.path.join(data, "cavey.db"), uri=True)
    db.row_factory = sqlite3.Row
    return db, db.execute("SELECT * FROM files ORDER BY folder DESC, created").fetchall()


def load_state(path):
    done = {}
    if os.path.exists(path):
        with open(path) as f:
            lines = f.readlines()
        for line in lines:
            try:
                i, v, gid = line.split()
                done[i] = (int(v), gid)
            except ValueError:
                pass  # torn last line after a crash: the object is copied again under the same name check
    return done


def blob_path(data, r):
    return os.path.join(data, "blobs", r["blob"][:2], r["blob"]) if r["blob"] else None


def upload(uri, path, size):
    off, fails, stalls = 0, 0, 0
    while True:
        try:
            if fails:
                body, rng = b"", "bytes */%d" % size
            else:
                with open(path, "rb") as f:
                    f.seek(off)
                    body = f.read(CHUNK)
                rng = "bytes %d-%d/%d" % (off, off + len(body) - 1, size)
            code, h, raw = http("PUT", uri, body, {"Content-Range": rng, "Content-Type": "application/octet-stream"})
            if code in (200, 201):
                return json.loads(raw)
            if code == 308:
                got = int(h["range"].split("-")[1]) + 1 if "range" in h else 0
                if got > off or fails:  # progress, or the answer to "how much do you have?"
                    stalls = 0 if got > off else stalls + 1
                    if stalls > 6:
                        raise RuntimeError("upload makes no progress")
                    off, fails = got, 0
                    continue
            elif code < 500 and code not in (408, 429):
                raise RuntimeError("upload rejected: %d %s" % (code, raw[:200]))
        except OSError:
            pass
        fails += 1
        if fails > 6:
            raise RuntimeError("upload keeps failing")
        time.sleep(min(2 ** fails, 30))


def existing(url, key):
    """Every object already in the store: name -> list of Drive files."""
    out, page, tok = {}, None, gateway(url, {"a": "importToken", "key": key})
    while True:
        q = {"q": "'%s' in parents and trashed = false" % tok["store"], "pageSize": "1000",
             "fields": "nextPageToken,files(id,name,size,sha256Checksum,description,properties,modifiedTime)"}
        if page:
            q["pageToken"] = page
        code, _, raw = http("GET", DRIVE + "/files?" + urllib.parse.urlencode(q), None, {"Authorization": "Bearer " + tok["token"]})
        if code != 200:
            raise RuntimeError("list failed: %d" % code)
        j = json.loads(raw)
        for f in j["files"]:
            out.setdefault(f["name"], []).append(f)
        page = j.get("nextPageToken")
        if not page:
            return out


def copy(url, key, data, state):
    db, all_rows = rows(data)
    db.close()
    done = load_state(state)
    there = existing(url, key)
    lock = threading.Lock()
    todo, replaced = [], 0
    with open(state, "a") as log:
        for r in all_rows:
            old = there.get(r["id"])
            if old and old[0].get("modifiedTime") == iso(r["modified"]) and old[0]["description"] == r["meta"]:
                if r["id"] not in done:  # uploaded, but the answer was lost
                    log.write("%s %d %s\n" % (r["id"], r["version"], old[0]["id"]))
            elif r["id"] in done and done[r["id"]][0] == r["version"]:
                continue  # copied a moment ago: Drive search lags behind
            else:
                replaced += r["id"] in done or bool(old)
                todo.append(r)
        log.flush()
        todo = todo[:int(os.environ.get("LIMIT", len(todo)))]  # trial run
        total, sent, start, failed = sum(r["size"] for r in todo), [0, 0], time.time(), []

        def one(r, j):
            if r["id"] in j["ids"]:
                gid = j["ids"][r["id"]]
            elif j["uris"].get(r["id"]):
                gid = upload(j["uris"][r["id"]], blob_path(data, r), r["size"])["id"]
            else:
                raise RuntimeError("no upload address")
            with lock:
                log.write("%s %d %s\n" % (r["id"], r["version"], gid))
                log.flush()
                sent[0] += 1
                sent[1] += r["size"]
                if sent[0] % 100 == 0:
                    rate = sent[1] / max(1, time.time() - start)
                    print("%d/%d  %.1f/%.1f GB  %.1f MB/s" % (sent[0], len(todo), sent[1] / 1e9, total / 1e9, rate / 1e6), flush=True)

        with cf.ThreadPoolExecutor(WORKERS) as pool:
            for i in range(0, len(todo), 40):
                part = todo[i:i + 40]
                j = gateway(url, {"a": "importBegin", "key": key, "items": [
                    {"id": r["id"], "gid": there[r["id"]][0]["id"] if r["id"] in there else done.get(r["id"], (0, ""))[1], "parent": r["parent"] or "", "nameTag": r["name_tag"], "meta": r["meta"], "owner": r["owner_id"] or "",
                     "folder": bool(r["folder"]), "trashed": bool(r["trashed"]), "size": r["size"],
                     "created": iso(r["created"]), "modified": iso(r["modified"])} for r in part]})
                for r, fut in [(r, pool.submit(one, r, j)) for r in part]:
                    try:
                        fut.result()
                    except Exception as e:  # rerun picks it up
                        failed.append(r["id"])
                        print("failed %s: %s" % (r["id"], e), flush=True)
    print("copied %d (replaced %d), left %d" % (sent[0], replaced, len(failed)))
    return 1 if failed else 0


def verify(url, key, data, state):
    db, all_rows = rows(data)
    db.close()
    there, bad = existing(url, key), []

    def one(r):
        fs = there.get(r["id"], [])
        if len(fs) != 1:
            return "%s: %d copies" % (r["id"], len(fs))
        f, p = fs[0], fs[0]["properties"]
        h = hashlib.sha256()
        if r["blob"]:
            with open(blob_path(data, r), "rb") as b:
                for c in iter(lambda: b.read(1 << 20), b""):
                    h.update(c)
        ok = (int(f.get("size", 0)) == r["size"] and (f.get("sha256Checksum") == h.hexdigest() or not r["size"] and not f.get("sha256Checksum")) and f["description"] == r["meta"] and
              p["c"] == r["id"] and p.get("p", "") == (r["parent"] or "") and p["g"] == r["name_tag"] and
              p.get("f", "") == ("1" if r["folder"] else "") and p.get("s", "") == ("t" if r["trashed"] else "") and
              p.get("o", "") == (r["owner_id"] or ""))
        return None if ok else "%s: differs" % r["id"]

    with cf.ThreadPoolExecutor(3) as pool:
        bad = [x for x in pool.map(one, all_rows) if x]
    extra = set(there) - {r["id"] for r in all_rows}
    print("checked %d objects, bad %d, only on Drive %d" % (len(all_rows), len(bad), len(extra)))
    for b in bad[:50]:
        print(b)
    for i in sorted(extra)[:50]:
        print("only on Drive (deleted on the VPS after copying?):", i)
    return 1 if bad or extra else 0


def users(url, key, data, _):
    db, _ = rows(data)
    now = int(time.time())
    us = [{"id": u["id"], "username": u["username"], "email": u["email"], "name": u["display_name"], "role": u["role"], "disabled": bool(u["disabled"])}
          for u in db.execute("SELECT * FROM users")]
    ss = [{"hash": bytes(s["refresh_hash"]).hex(), "user": s["user_id"], "until": s["refresh_until"]}
          for s in db.execute("SELECT * FROM sessions WHERE refresh_until > ?", (now,))]
    with_password = db.execute("SELECT count(*) FROM users WHERE password_hash IS NOT NULL").fetchone()[0]
    j = gateway(url, {"a": "importUsers", "key": key, "users": us, "sessions": ss})
    db.close()
    print("users %d, sign-ins %d, need a new password %d" % (j["users"], j["sessions"], with_password))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[1] not in ("copy", "verify", "users"):
        sys.exit(__doc__)
    secret = sys.stdin.readline().strip()
    sys.exit(globals()[sys.argv[1]](sys.argv[2], secret, sys.argv[3], sys.argv[4]))
