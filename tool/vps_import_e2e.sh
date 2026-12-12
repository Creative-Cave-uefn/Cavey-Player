#!/usr/bin/env bash
# Синтетическая выгрузка Диска → cavey-seal → импорт в временный сервер → test/vps_import_test.dart.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
port="${PORT:-18096}"
cleanup() { kill "${pid:-0}" 2>/dev/null || true; wait "${pid:-0}" 2>/dev/null || true; rm -rf "$work" 2>/dev/null || true; }
trap cleanup EXIT
(cd "$root/server" && go build -o "$work/cavey" . && go build -o "$work/cavey-seal" ./cmd/cavey-seal)
python -I - "$work/export" <<'PY'
import hashlib, json, os, sys
out = sys.argv[1]; os.makedirs(f"{out}/objects")
def meta(i, name, mime, parent, size, owner="friend@example.com"):
    return {"id": i, "name": name, "mimeType": mime, "trashed": False, "parents": [parent], "size": size,
            "properties": {"cave_source": "deezer"}, "createdTime": "2025-01-02T03:04:05.000Z",
            "modifiedTime": "2025-06-07T08:09:10.123Z", "owners": [{"emailAddress": owner, "displayName": "Friend"}]}
hub = "1HubFolder0000"
inv = {
  "1LibraryJson00": meta("1LibraryJson00", "library.json", "application/json", hub, "19", "e2e@example.com"),
  "1CaveData0000a": meta("1CaveData0000a", "cave-data", "application/vnd.google-apps.folder", hub, ""),
  "1SongFile0000a": meta("1SongFile0000a", "Song.mp3", "audio/mpeg", "1CaveData0000a", "400000"),
  "1EmptyFile000a": meta("1EmptyFile000a", "empty.json", "application/json", "1CaveData0000a", "0"),
}
blobs = {"1LibraryJson00": b'{"v":1,"tracks":{}}', "1SongFile0000a": b"flac" * 100000, "1EmptyFile000a": b""}
files = []
for i, b in blobs.items():
    open(f"{out}/objects/{i}", "wb").write(b)
    files.append({"id": i, "sha256": hashlib.sha256(b).hexdigest(), "size": len(b), "metadata": inv[i]})
json.dump({"version": 1, "complete": True, "libraryId": "1LibraryJson00", "files": files, "inventory": inv, "errors": {}},
          open(f"{out}/manifest.json", "w"))
PY
"$work/cavey-seal" keygen "$work/library.key" >/dev/null
"$work/cavey-seal" seal "$work/library.key" "$work/export" "$work/data/incoming" --root-owner e2e@example.com
"$work/cavey-seal" verify "$work/library.key" "$work/export" "$work/data/incoming"
export CAVEY_DATA="$work/data" CAVEY_LISTEN="127.0.0.1:$port" CAVEY_TRUST_PROXY=false
printf '%s\n' 'e2e-only-long-password' | "$work/cavey" user-create e2e e2e@example.com owner
printf '%s\n' 'e2e-only-long-password' | "$work/cavey" user-create friend friend@example.com member
"$work/cavey" import "$work/data/incoming"
"$work/cavey" storage-verify
"$work/cavey" serve > "$work/server.log" 2>&1 &
pid=$!
for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null 2>&1 && break; sleep 0.2; done
cd "$root"
export CAVEY_TEST_SERVER="http://127.0.0.1:$port" CAVEY_TEST_PASSWORD='e2e-only-long-password' CAVEY_TEST_KEY="$work/library.key"
CAVEY_TEST_PHASE=1 flutter test test/vps_import_test.dart

# Догоняющий импорт: на «Диске» поменялся library.json и появился новый трек
cp "$work/export/manifest.json" "$work/manifest.base.json"
python -I - "$work/export" <<'PY'
import hashlib, json, sys
out = sys.argv[1]; m = json.load(open(f"{out}/manifest.json"))
def put(i, b, meta):
    open(f"{out}/objects/{i}", "wb").write(b)
    m["files"] = [f for f in m["files"] if f["id"] != i] + [{"id": i, "sha256": hashlib.sha256(b).hexdigest(), "size": len(b), "metadata": meta}]
    m["inventory"][i] = meta
lib = dict(m["inventory"]["1LibraryJson00"]); lib["modifiedTime"] = "2025-07-01T00:00:00.000Z"; lib["size"] = "27"
put("1LibraryJson00", b'{"v":1,"tracks":{"a":{}},"x":1}'[:27], lib)
new = dict(m["inventory"]["1SongFile0000a"]); new.update(id="1NewSong0000aa", name="New.mp3", size="5000")
put("1NewSong0000aa", b"n" * 5000, new)
json.dump(m, open(f"{out}/manifest.json", "w"))
PY
"$work/cavey-seal" seal "$work/library.key" "$work/export" "$work/data/delta" --root-owner e2e@example.com --base "$work/manifest.base.json"
"$work/cavey-seal" verify "$work/library.key" "$work/export" "$work/data/delta"
CAVEY_DATA="$work/data" "$work/cavey" import "$work/data/delta"
CAVEY_TEST_PHASE=2 flutter test test/vps_import_test.dart
