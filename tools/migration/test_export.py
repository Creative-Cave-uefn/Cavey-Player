import unittest
from export_drive import referenced_assets, check_id, kind_of
class ExportTests(unittest.TestCase):
    def test_refs(self):
        data={"tracks":{"a":{"c":"cover1"}}, "edits":{"u:x":{"av":"avatar","bn":"banner"},"album:a":{"cv":"art"},"a":{"cv":""}}}
        self.assertEqual(referenced_assets(data),{"cover1","avatar","banner","art"})
    def test_path(self):
        for v in ("../a","a/b","a%2fb",""):
            with self.assertRaises(ValueError):
                check_id(v)
    def test_indexed(self):
        self.assertEqual(kind_of({"id":"x","mimeType":"application/octet-stream"},{"x"},set()),"audio")
if __name__=="__main__":
    unittest.main()
