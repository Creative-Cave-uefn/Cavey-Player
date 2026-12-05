"""Fixed offline device diagnostics. No network or provider acquisition."""
import concurrent.futures
import configparser
import hashlib
import importlib
import json
import platform
import shutil
import sys
import time
import wave
from pathlib import Path


def run(directory):
    root = Path(directory)
    checks = []

    def record(name, status, detail):
        checks.append(dict(name=name, status=status, detail=str(detail)))

    def check(name, fn):
        try:
            record(name, "pass", fn())
        except Exception as exc:
            record(name, "fail", type(exc).__name__)

    def filesystem():
        p = root / "diagnostic.ini"
        cfg = configparser.ConfigParser(interpolation=None)
        cfg["test"] = {"value": "100% local"}
        with p.open("w", encoding="utf-8") as handle:
            cfg.write(handle)
        restored = configparser.ConfigParser(interpolation=None)
        restored.read(p, encoding="utf-8")
        if restored["test"]["value"] != "100% local":
            raise ValueError("configuration mismatch")
        return "Temporary configuration round trip"

    def wav():
        path = root / "diagnostic.wav"
        with wave.open(str(path), "wb") as stream:
            stream.setnchannels(1)
            stream.setsampwidth(2)
            stream.setframerate(8000)
            stream.writeframes(bytes(16000))
        with wave.open(str(path), "rb") as stream:
            if stream.getnframes() != 8000 or stream.getframerate() != 8000:
                raise ValueError("wave mismatch")
        return "PCM WAV 1 second"

    check("Python file I/O and config", filesystem)
    check("Python WAV round trip", wav)

    for workers in (1, 3, 6):
        def benchmark(n=workers):
            data = bytes(262144)
            def task(_):
                digest = hashlib.sha256()
                for _ in range(32):
                    digest.update(data)
                return digest.hexdigest()
            start = time.monotonic()
            with concurrent.futures.ThreadPoolExecutor(max_workers=n) as pool:
                results = list(pool.map(task, range(12)))
            if len(results) != 12 or len(set(results)) != 1:
                raise ValueError("worker result mismatch")
            return f"12 jobs, {n} workers, {(time.monotonic()-start)*1000:.0f} ms"
        check(f"Python worker pool {workers}", benchmark)

    for module_name in ("requests", "mutagen"):
        try:
            module = importlib.import_module(module_name)
            record("Import " + module_name, "pass",
                   getattr(module, "__version__", getattr(module, "version_string", "available")))
        except ImportError:
            record("Import " + module_name, "skip", "Not bundled / import unavailable")
        except Exception as exc:
            record("Import " + module_name, "fail", type(exc).__name__)

    try:
        from mutagen.mp3 import MP3
        from mutagen.id3 import ID3, TIT2
        from mutagen.flac import FLAC
    except ImportError:
        record("Mutagen MP3/FLAC tags", "skip", "Mutagen unavailable in APK")
    except Exception as exc:
        record("Mutagen MP3/FLAC tags", "fail", type(exc).__name__)
    else:
        def mp3():
            path = root / "tag-test.mp3"
            shutil.copyfile(root / "a.mp3", path)
            before = MP3(path).info.length
            tags = ID3(path)
            tags.add(TIT2(encoding=3, text=["Cavey diagnostic"]))
            tags.save(path)
            if str(ID3(path)["TIT2"]) != "Cavey diagnostic" or before <= 0 or abs(MP3(path).info.length-before) > 0.02:
                raise ValueError("MP3 tag mismatch")
            return f"{before:.3f} sec"
        def flac():
            path = root / "tag-test.flac"
            shutil.copyfile(root / "c.flac", path)
            tags = FLAC(path)
            before = tags.info.length
            tags["title"] = "Cavey diagnostic"
            tags.save()
            after = FLAC(path)
            if after["title"] != ["Cavey diagnostic"] or before <= 0 or abs(after.info.length-before) > 0.02:
                raise ValueError("FLAC tag mismatch")
            return f"{before:.3f} sec"
        check("Mutagen MP3 tags", mp3)
        check("Mutagen FLAC tags", flac)
    return json.dumps(dict(python=sys.version.split()[0], machine=platform.machine(), checks=checks))
