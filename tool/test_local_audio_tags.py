import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("local_audio_tags", ROOT / "tool/android/local_audio_tags.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class LocalAudioTags(unittest.TestCase):
    def test_mp3_and_flac(self):
        from mutagen import File
        from mutagen.mp3 import MP3
        tags = dict(artist="Artist", title="Title / тест", album="Album", albumartist="Other",
                    tracknumber="2", discnumber="2", date="2024")
        cover = ROOT / "test/fixtures/cover.jpg"
        for fixture in ("a.mp3", "c.flac"):
            source = ROOT / "test/fixtures" / fixture
            before = hashlib.sha256(source.read_bytes()).digest()
            with tempfile.TemporaryDirectory() as tmp:
                result = json.loads(module.prepare_local(str(source), tmp, json.dumps(tags), 3, str(cover)))
                dest = Path(result["path"])
                self.assertEqual(dest.parent, Path(tmp))
                self.assertEqual(dest.suffix, source.suffix)
                audio = File(dest)
                self.assertGreater(audio.info.length, 0)
                pictures = audio.tags.getall("APIC") if isinstance(audio, MP3) else audio.pictures
                self.assertTrue(any(p.type == 3 and p.data == cover.read_bytes() for p in pictures))
                self.assertEqual(hashlib.sha256(source.read_bytes()).digest(), before)

    def test_duration_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = json.loads(module.prepare_local(str(ROOT / "test/fixtures/a.mp3"), tmp,
                json.dumps(dict(artist="A", title="T")), 180, "missing"))
            self.assertEqual(result["error"], "duration")
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_invalid_audio(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "bad.mp3"
            source.write_text("not audio")
            result = json.loads(module.prepare_local(str(source), tmp,
                json.dumps(dict(artist="A", title="T")), 0, "missing"))
            self.assertEqual(result["error"], "format")

    def test_filename(self):
        self.assertNotIn("/", module.safe_filename("../x/y"))
        self.assertEqual(module.safe_filename("CON"), "_CON")
        self.assertLessEqual(len(module.safe_filename("я" * 200).encode()), 180)


if __name__ == "__main__":
    unittest.main(verbosity=2)
