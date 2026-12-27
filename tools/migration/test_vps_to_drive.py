"""End to end: a fake VPS store -> the real Code.gs on the Google mock. Run: python test_vps_to_drive.py"""
import contextlib
import hashlib
import io
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
import urllib.request

os.environ["CAVEY_DRIVE"] = "http://127.0.0.1:18204/drive/v3"
import vps_to_drive as m  # noqa: E402

GW = "http://127.0.0.1:18204/gateway"


def control(**b):
    return json.load(urllib.request.urlopen("http://127.0.0.1:18204/test", json.dumps(b).encode()))


class Move(unittest.TestCase):
    def test_copy_resume_verify_users(self):
        here = os.path.dirname(os.path.abspath(__file__))
        node = subprocess.Popen(["node", os.path.join(here, "..", "gateway", "mock.mjs"), "18204"], stdout=subprocess.PIPE, env={**os.environ, "LAG": "0"})
        self.addCleanup(lambda: (node.kill(), node.wait(), node.stdout.close()))
        node.stdout.readline()
        control(prop="IMPORT_KEY", value="secret")
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
            db = sqlite3.connect(os.path.join(d, "cavey.db"))
            self.addCleanup(db.close)
            db.executescript("""CREATE TABLE files(id TEXT,parent TEXT,folder INT,name_tag TEXT,meta TEXT,size INT,blob TEXT,version INT,created INT,modified INT,owner_id TEXT,trashed INT);
              CREATE TABLE users(id TEXT,username TEXT,email TEXT,display_name TEXT,password_hash TEXT,role TEXT,disabled INT);
              CREATE TABLE sessions(refresh_hash BLOB,user_id TEXT,refresh_until INT);""")
            for i in range(95):
                data = os.urandom([0, 100, 300000, 9 * 1024 * 1024 + 5][i % 4 if i < 8 else 1])
                name = hashlib.md5(str(i).encode()).hexdigest() if data else None
                if name:
                    os.makedirs(os.path.join(d, "blobs", name[:2]), exist_ok=True)
                    with open(os.path.join(d, "blobs", name[:2], name), "wb") as f:
                        f.write(data)
                db.execute("INSERT INTO files VALUES(?,?,?,?,?,?,?,1,?,?,?,?)", ("object%03d" % i, None if i == 0 else "object000", i == 0, "a" * 32,
                           "bWV0YQ==", len(data), name, 1700000000123, 1700000001456, "u1", i == 9))
            db.execute("INSERT INTO users VALUES('u1','one','o@x.y','',NULL,'owner',0)")
            db.execute("INSERT INTO sessions VALUES(?,'u1',9999999999)", (hashlib.sha256(b"r").digest(),))
            db.commit()
            state, out = os.path.join(d, "state"), io.StringIO()
            with contextlib.redirect_stdout(out):
                control(dropChunk=3)
                self.assertEqual(m.copy(GW, "secret", d, state), 0)
                self.assertEqual(m.verify(GW, "secret", d, state), 0, out.getvalue())
                # lost state: nothing is uploaded twice
                os.remove(state)
                self.assertEqual(m.copy(GW, "secret", d, state), 0)
                self.assertEqual(m.verify(GW, "secret", d, state), 0, out.getvalue())
                # verify notices a stale copy; the next copy replaces it in place
                db.execute("UPDATE files SET version=2, modified=1700000009999, meta='bmV3' WHERE id IN ('object003','object005','object000')")
                db.commit()
                self.assertEqual(m.verify(GW, "secret", d, state), 1)
                self.assertEqual(m.copy(GW, "secret", d, state), 0)
                self.assertEqual(m.verify(GW, "secret", d, state), 0, out.getvalue())
                self.assertEqual(m.users(GW, "secret", d, state), 0)
            self.assertIn("copied 3 (replaced 3), left 0", out.getvalue())
            f = control(run="Drive.Files.list({q:\"'\"+P_().getProperty('STORE_ID')+\"' in parents\",pageSize:1000}).files.filter(function(f){return f.name=='object009'})[0]")["result"]
            self.assertEqual((f["createdTime"], f["modifiedTime"], f["properties"]["s"]), ("2023-11-14T22:13:20.123Z", "2023-11-14T22:13:21.456Z", "t"))
            with self.assertRaises(SystemExit):
                m.users(GW, "wrong", d, state)
            db.close()


if __name__ == "__main__":
    unittest.main()
