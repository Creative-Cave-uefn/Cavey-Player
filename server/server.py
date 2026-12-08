"""Cavey desktop PoC: filesystem storage, no Google services or dependencies."""
import argparse
import base64
import datetime
import hmac
import json
import mimetypes
import os
from pathlib import Path
import re
import shutil
import tempfile
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

ROOT_ID = "local_root"
OWNER = {"emailAddress": "local@cavey.invalid", "displayName": "Local server"}
FOLDER = "application/vnd.google-apps.folder"  # legacy client model marker
MAX_UPLOAD = 2 * 1024**3


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def safe_name(name):
    if (not isinstance(name, str) or not name or name.startswith(".") or name.endswith((" ", "."))
            or re.search(r'[\\/:*?"<>|\x00-\x1f]', name)
            or name.split(".")[0].upper() in
            {"CON", "PRN", "AUX", "NUL", *("COM" + str(i) for i in range(1, 10)),
             *("LPT" + str(i) for i in range(1, 10))}):
        raise ApiError(400, "Invalid file name")
    return name


class Storage:
    def __init__(self, root):
        self.root = Path(root).resolve()
        self.root.mkdir(parents=True, exist_ok=True)
        self.lock = threading.RLock()
        library = self.root / "library.json"
        if not library.exists():
            with library.open("x", encoding="utf-8") as f:
                json.dump({"members": {OWNER["emailAddress"]: OWNER["displayName"]}}, f)
        self.resolve(self.id(library))

    def id(self, path):
        if path == self.root:
            return ROOT_ID
        raw = path.relative_to(self.root).as_posix().encode("utf-8")
        return "local_id_" + base64.urlsafe_b64encode(raw).decode().rstrip("=")

    def resolve(self, file_id):
        if file_id == ROOT_ID:
            return self.root
        if not isinstance(file_id, str) or not re.fullmatch(r"local_id_[A-Za-z0-9_-]+", file_id):
            raise ApiError(404, "Unknown file")
        try:
            raw = file_id[9:]
            relative = base64.urlsafe_b64decode(raw + "=" * (-len(raw) % 4)).decode("utf-8")
            path = self.root
            for part in relative.split("/"):
                safe_name(part)
                path = path / part
                if path.is_symlink() or getattr(path, "is_junction", lambda: False)():
                    raise ApiError(403, "Links are not supported")
            if self.id(path) != file_id or path.resolve() != path:
                raise ApiError(403, "Invalid path")
        except (ValueError, UnicodeError, OSError):
            raise ApiError(400, "Invalid file ID")
        if not path.exists():
            raise ApiError(404, "File not found")
        return path

    def metadata(self, path):
        stat = path.stat()
        def timestamp(seconds):
            return datetime.datetime.fromtimestamp(seconds, datetime.timezone.utc).isoformat()
        return {
            "id": self.id(path), "name": path.name if path != self.root else "Cavey Server",
            "mimeType": FOLDER if path.is_dir() else mimetypes.guess_type(path.name)[0] or "application/octet-stream",
            "size": str(0 if path.is_dir() else stat.st_size),
            "modifiedTime": timestamp(stat.st_mtime), "createdTime": timestamp(stat.st_ctime),
            "version": str(stat.st_mtime_ns),
            "parents": [] if path == self.root else [self.id(path.parent)],
            "owners": [OWNER], "properties": {}, "trashed": False,
            "capabilities": {"canTrash": path != self.root and path.name != "library.json"},
        }

    def children(self, directory):
        if not directory.is_dir():
            raise ApiError(400, "Not a directory")
        for path in sorted(directory.iterdir(), key=lambda p: p.name.casefold()):
            try:
                self.resolve(self.id(path))
            except ApiError:
                continue
            if path.is_file() or path.is_dir():
                yield path

    def unique(self, parent, name):
        safe_name(name)
        if not parent.is_dir():
            raise ApiError(400, "Not a directory")
        path = parent / name
        n = 1
        while path.exists() or path.is_symlink():
            path = parent / (Path(name).stem + " (" + str(n) + ")" + Path(name).suffix)
            n += 1
        return path

    def write(self, stream, length, parent=None, name=None, replace=None):
        if length < 0 or length > MAX_UPLOAD:
            raise ApiError(413, "File too large")
        if replace is not None:
            dest = self.resolve(replace)
            if not dest.is_file():
                raise ApiError(400, "Not a file")
            directory = dest.parent
        else:
            directory = self.resolve(parent)
            safe_name(name)
            if not directory.is_dir():
                raise ApiError(400, "Not a directory")
        fd, tmp = tempfile.mkstemp(prefix=".cavey-upload-", dir=directory)
        try:
            with os.fdopen(fd, "wb") as out:
                remaining = length
                while remaining:
                    data = stream.read(min(remaining, 1024 * 1024))
                    if not data:
                        raise ApiError(400, "Incomplete upload")
                    out.write(data)
                    remaining -= len(data)
                out.flush()
                os.fsync(out.fileno())
            with self.lock:
                if replace is None:
                    dest = self.unique(directory, name)
                else:
                    dest = self.resolve(replace)
                os.replace(tmp, dest)
                return self.metadata(dest)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)

    def trash(self, path):
        if path == self.root or path.name == "library.json":
            raise ApiError(403, "Protected library file")
        with self.lock:
            trash = self.root / ".cavey-trash"
            trash.mkdir(exist_ok=True)
            if trash.is_symlink() or trash.resolve() != trash:
                raise ApiError(403, "Invalid trash directory")
            path.rename(trash / (uuid.uuid4().hex + "-" + path.name))


class Handler(BaseHTTPRequestHandler):
    server_version = "CaveyServer/0.1"
    protocol_version = "HTTP/1.1"

    @property
    def storage(self):
        return self.server.storage

    def reply(self, status, payload):
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def length(self):
        try:
            n = int(self.headers.get("Content-Length", "-1"))
        except ValueError:
            raise ApiError(400, "Invalid Content-Length")
        if n < 0:
            raise ApiError(411, "Content-Length required")
        return n

    def body_json(self):
        n = self.length()
        if n > 1024 * 1024:
            raise ApiError(413, "JSON too large")
        try:
            return json.loads(self.rfile.read(n))
        except (ValueError, UnicodeError):
            raise ApiError(400, "Invalid JSON")

    def media(self, path):
        if not path.is_file():
            raise ApiError(400, "Not a file")
        with path.open("rb") as f:
            size = os.fstat(f.fileno()).st_size
            start, end, status = 0, size - 1, 200
            header = self.headers.get("Range")
            if header:
                match = re.fullmatch(r"bytes=(\d*)-(\d*)", header)
                if match and (match[1] or match[2]) and size:
                    if match[1]:
                        start = int(match[1])
                        end = min(int(match[2]), size - 1) if match[2] else size - 1
                    else:
                        start = max(0, size - int(match[2]))
                    valid = start <= end and start < size
                else:
                    valid = False
                if not valid:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                status = 206
            count = max(0, end - start + 1)
            self.send_response(status)
            self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(count))
            if status == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()
            if self.command == "HEAD":
                return
            f.seek(start)
            while count:
                data = f.read(min(count, 1024 * 1024))
                if not data:
                    self.close_connection = True
                    break
                self.wfile.write(data)
                count -= len(data)

    def dispatch(self):
        token = self.server.token
        if token and not hmac.compare_digest(self.headers.get("Authorization", "").encode(),
                                             ("Bearer " + token).encode()):
            raise ApiError(401, "Invalid server token")
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        method = self.command
        path = url.path
        read = method in ("GET", "HEAD")
        storage = self.storage
        if path == "/health" and read:
            return self.reply(200, {"ok": True})
        if path == "/api/about" and read:
            total, used, _ = shutil.disk_usage(storage.root)
            return self.reply(200, {"storageQuota": {"usage": str(used), "limit": str(total)}})
        if path == "/api/files" and read:
            query = q.get("q", "")
            parent = re.search(r"'([^']+)' in parents", query)
            name = re.search(r"name = '((?:\\.|[^'])*)'", query)
            if not parent and name and name[1] == "library.json":
                return self.reply(200, {"files": [storage.metadata(storage.resolve(storage.id(storage.root / "library.json")))]})
            folder = storage.resolve(parent[1] if parent else ROOT_ID)
            wanted = re.sub(r"\\(.)", r"\1", name[1]) if name else None
            items = [storage.metadata(p) for p in storage.children(folder)
                     if wanted is None or p.name == wanted]
            return self.reply(200, {"files": items})
        if path == "/api/files" and method == "POST":
            body = self.body_json()
            if not isinstance(body, dict) or body.get("mimeType") != FOLDER:
                raise ApiError(400, "Only folder creation is supported here")
            parents = body.get("parents") or [ROOT_ID]
            with storage.lock:
                parent = storage.resolve(parents[0])
                name = safe_name(body.get("name", ""))
                existing = parent / name
                if existing.is_dir() and not existing.is_symlink() and existing.resolve() == existing:
                    new = existing
                else:
                    new = storage.unique(parent, name)
                    new.mkdir()
                return self.reply(201, storage.metadata(new))
        if path == "/api/upload" and method == "POST":
            meta = storage.write(self.rfile, self.length(), q.get("parent"), q.get("name"), q.get("id"))
            return self.reply(201, meta)
        match = re.fullmatch(r"/api/write/files/([^/]+)", path)
        if match and method == "PATCH" and q.get("uploadType") == "media":
            meta = storage.write(self.rfile, self.length(), replace=match[1])
            return self.reply(200, meta)
        match = re.fullmatch(r"/api/files/([^/]+)", path)
        if match:
            file = storage.resolve(match[1])
            if read:
                if q.get("alt") == "media":
                    return self.media(file)
                return self.reply(200, storage.metadata(file))
            if method == "DELETE":
                storage.trash(file)
                return self.reply(200, {})
            if method == "PATCH":
                body = self.body_json()
                if isinstance(body, dict) and body.get("trashed") is True:
                    storage.trash(file)
                    return self.reply(200, {})
        raise ApiError(404, "Endpoint not supported in PoC")

    def handle_api(self):
        try:
            self.dispatch()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except ApiError as e:
            self.close_connection = True
            self.reply(e.status, {"error": {"message": str(e)}})
        except (OSError, ValueError, TypeError, KeyError) as e:
            self.close_connection = True
            self.log_error("Storage error: %s", type(e).__name__)
            self.reply(500, {"error": {"message": "Storage error"}})

    do_GET = do_HEAD = do_POST = do_PATCH = do_DELETE = handle_api


def make_server(root, host="127.0.0.1", port=8765, token=""):
    if host not in ("127.0.0.1", "localhost") and not token:
        raise ValueError("A token is required when listening on the network")
    server = ThreadingHTTPServer((host, port), Handler)
    server.storage = Storage(root)
    server.token = token
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, help="Dedicated music/library directory")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--token", default=os.environ.get("CAVEY_SERVER_TOKEN", ""))
    args = parser.parse_args()
    with make_server(args.root, args.host, args.port, args.token) as server:
        print(f"Cavey server listening on {args.host}:{args.port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
