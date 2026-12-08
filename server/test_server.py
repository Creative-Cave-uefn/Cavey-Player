import json
import tempfile
import threading
import unittest
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from server import make_server, ROOT_ID


class ServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "Music").mkdir()
        (self.root / "Music" / "тест.mp3").write_bytes(b"0123456789")
        self.server = make_server(self.root, port=0, token="test-token")
        self.base = "http://127.0.0.1:" + str(self.server.server_port)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.tmp.cleanup()

    def req(self, path, method="GET", data=None, headers=None, auth=True):
        h = {"Authorization": "Bearer test-token"} if auth else {}
        h.update(headers or {})
        with urlopen(Request(self.base + path, data=data, method=method, headers=h), timeout=5) as res:
            return res.status, res.read(), res.headers

    def listing(self, parent):
        return json.loads(self.req("/api/files?" + urlencode({"q": f"'{parent}' in parents and trashed = false"}))[1])["files"]

    def test_auth(self):
        with self.assertRaises(HTTPError) as error:
            self.req("/health", auth=False)
        self.assertEqual(error.exception.code, 401)

    def test_root_listing_stream_range(self):
        music = next(x for x in self.listing(ROOT_ID) if x["name"] == "Music")
        track = self.listing(music["id"])[0]
        self.assertEqual(track["name"], "тест.mp3")
        url = "/api/files/" + track["id"] + "?alt=media"
        self.assertEqual(self.req(url)[1], b"0123456789")
        status, data, headers = self.req(url, headers={"Range": "bytes=2-5"})
        self.assertEqual((status, data, headers["Content-Range"]), (206, b"2345", "bytes 2-5/10"))
        with self.assertRaises(HTTPError) as error:
            self.req(url, headers={"Range": "bytes=99-"})
        self.assertEqual(error.exception.code, 416)

    def test_upload_replace_and_trash(self):
        url = "/api/upload?" + urlencode({"parent": ROOT_ID, "name": "new.mp3"})
        meta = json.loads(self.req(url, "POST", b"abc")[1])
        self.assertEqual((self.root / "new.mp3").read_bytes(), b"abc")
        self.req("/api/upload?" + urlencode({"id": meta["id"]}), "POST", b"def")
        self.assertEqual((self.root / "new.mp3").read_bytes(), b"def")
        self.req("/api/files/" + meta["id"], "PATCH", b'{"trashed":true}')
        self.assertFalse((self.root / "new.mp3").exists())
        self.assertEqual(len(list((self.root / ".cavey-trash").iterdir())), 1)

    def test_library_persistence_and_path_restriction(self):
        library = next(x for x in self.listing(ROOT_ID) if x["name"] == "library.json")
        self.req("/api/write/files/" + library["id"] + "?uploadType=media", "PATCH", b'{"playlists":[]}')
        self.assertEqual(json.loads((self.root / "library.json").read_text()), {"playlists": []})
        with self.assertRaises(HTTPError) as error:
            self.req("/api/upload?" + urlencode({"parent": ROOT_ID, "name": "../escape"}), "POST", b"x")
        self.assertEqual(error.exception.code, 400)


if __name__ == "__main__":
    unittest.main()
