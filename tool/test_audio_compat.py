"""Offline host smoke tests. These do not import a music-service engine."""
import concurrent.futures
import configparser
import shutil
import tempfile
import threading
import unittest
from pathlib import Path

import mutagen
from mutagen.flac import FLAC
from mutagen.id3 import ID3, TIT2
from mutagen.mp3 import MP3

FIXTURES = Path(__file__).resolve().parents[1] / "test" / "fixtures"


class AudioCompatibility(unittest.TestCase):
    def test_mp3_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.mp3"
            shutil.copyfile(FIXTURES / "a.mp3", path)
            before = MP3(path).info.length
            tags = ID3(path)
            tags.add(TIT2(encoding=3, text=["Cavey offline test"]))
            tags.save(path)
            self.assertEqual(str(ID3(path)["TIT2"]), "Cavey offline test")
            self.assertAlmostEqual(MP3(path).info.length, before, places=2)
            self.assertGreater(before, 0)

    def test_flac_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.flac"
            shutil.copyfile(FIXTURES / "c.flac", path)
            audio = FLAC(path)
            before = audio.info.length
            audio["title"] = "Cavey offline test"
            audio.save()
            reread = FLAC(path)
            self.assertEqual(reread["title"], ["Cavey offline test"])
            self.assertAlmostEqual(reread.info.length, before, places=2)
            self.assertGreater(before, 0)

    def test_parallel_reads(self):
        # Independent local inputs, bounded worker pool and deterministic results.
        paths = [FIXTURES / "a.mp3", FIXTURES / "c.flac"] * 6
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            durations = list(pool.map(lambda p: mutagen.File(p).info.length, paths))
        self.assertEqual(len(durations), 12)
        self.assertTrue(all(d > 0 for d in durations))

    def test_cooperative_cancel(self):
        stopped = threading.Event()
        stopped.set()
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(lambda: "cancelled" if stopped.is_set() else "run")
            self.assertEqual(future.result(timeout=5), "cancelled")

    def test_configuration_sandbox(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "audio.ini"
            config = configparser.ConfigParser(interpolation=None)
            config["audio"] = {"format": "flac", "label": "100% local"}
            with path.open("w", encoding="utf-8") as handle:
                config.write(handle)
            restored = configparser.ConfigParser(interpolation=None)
            self.assertEqual(restored.read(path, encoding="utf-8"), [str(path)])
            self.assertEqual(restored["audio"]["label"], "100% local")
            self.assertEqual(restored["audio"]["format"], "flac")


if __name__ == "__main__":
    unittest.main(verbosity=2)
