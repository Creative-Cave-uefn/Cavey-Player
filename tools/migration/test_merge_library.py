import unittest

from merge_library import merge


class MergeTest(unittest.TestCase):
    def test_both_sides_kept(self):
        base = {"tracks": {"a": {"t": "A"}, "b": {"t": "B"}}, "likes": {"a": 1}, "playlists": [{"id": "p", "items": ["a"]}]}
        server = {"tracks": {"a": {"t": "A2"}, "b": {"t": "B"}}, "likes": {"a": 1, "b": 2}, "playlists": [{"id": "p", "items": ["a", "b"]}]}
        drive = {"tracks": {"a": {"t": "A"}, "c": {"t": "C"}}, "likes": {}, "playlists": [{"id": "p", "items": ["a"]}, {"id": "q", "items": []}]}
        out = merge(base, server, drive)
        self.assertEqual(out["tracks"], {"a": {"t": "A2"}, "c": {"t": "C"}})  # b deleted on Drive, a renamed on server
        self.assertEqual(out["likes"], {"b": 2})  # a unliked on Drive, b liked on server
        self.assertEqual(out["playlists"], [{"id": "p", "items": ["a", "b"]}, {"id": "q", "items": []}])

    def test_conflict_prefers_server(self):
        conflicts = []
        out = merge({"x": 1}, {"x": 2}, {"x": 3}, "", conflicts)
        self.assertEqual(out, {"x": 2})
        self.assertEqual(conflicts, ["/x"])

    def test_plain_lists_as_ordered_sets(self):
        out = merge({"l": ["a", "b", "c"]}, {"l": ["a", "b", "c", "s"]}, {"l": ["a", "c", "d"]})
        self.assertEqual(out["l"], ["a", "c", "s", "d"])

    def test_nothing_changed_on_drive(self):
        base = {"tracks": {"a": 1}}
        server = {"tracks": {"a": 1, "b": 2}}
        self.assertEqual(merge(base, server, base), server)


if __name__ == "__main__":
    unittest.main()
