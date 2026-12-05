"""Exercise the actual device script with the packaged pure-Python asset on CI."""
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ASSET = ROOT / "android/app/src/main/assets/cavey_diagnostics/dependencies.zip"


class RuntimeDiagnostics(unittest.TestCase):
    def test_device_script_and_wheels(self):
        spec = importlib.util.spec_from_file_location(
            "cavey_runtime_diagnostics", ROOT / "tool/android/runtime_diagnostics.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        # CI executes with a clean venv. Verify imports originate from the
        # actual asset rather than an unrelated site-packages installation.
        with tempfile.TemporaryDirectory() as tmp:
            for name in ("a.mp3", "c.flac"):
                shutil.copyfile(ROOT / "test/fixtures" / name, Path(tmp) / name)
            result = json.loads(module.run(tmp, str(ASSET)))
            self.assertTrue(result["python"])
            failed = [item for item in result["checks"] if item["status"] != "pass"]
            self.assertFalse(failed, failed)
            names = {item["name"] for item in result["checks"]}
            self.assertIn("Stress 500 jobs repeat", names)
            self.assertIn("Mutagen MP3 tags", names)
            self.assertIn("Mutagen FLAC tags", names)
            for name in ("requests", "mutagen"):
                self.assertTrue(str(sys.modules[name].__file__).startswith(str(ASSET)))


if __name__ == "__main__":
    unittest.main(verbosity=2)
