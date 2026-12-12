"""Fixed offline device diagnostics. No network or provider acquisition."""
import concurrent.futures
import configparser
import gc
import hashlib
import importlib
import json
import platform
import shutil
import sys
import time
import tracemalloc
import wave
from pathlib import Path


def run(directory, dependency_zip=None):
    root = Path(directory)
    checks = []
    # Append rather than override any modules supplied by the existing runtime.
    if dependency_zip and dependency_zip not in sys.path:
        sys.path.append(dependency_zip)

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

    def stress(workers, count):
        data = bytes(262144)
        expected = hashlib.sha256(data * 4).hexdigest()
        def task(index):
            digest = hashlib.sha256()
            for _ in range(4):
                digest.update(data)
            return index, digest.hexdigest()
        gc.collect()
        tracemalloc.start()
        start = time.monotonic()
        try:
            before, _ = tracemalloc.get_traced_memory()
            with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
                results = list(pool.map(task, range(count)))
            if results != [(i, expected) for i in range(count)]:
                raise ValueError("stress results mismatch")
            del results
            elapsed = round((time.monotonic() - start) * 1000)
            gc.collect()
            after, peak = tracemalloc.get_traced_memory()
            return dict(jobs=count, workers=workers, elapsed_ms=elapsed,
                        python_alloc_before_bytes=before, python_alloc_after_bytes=after,
                        python_alloc_peak_bytes=peak)
        finally:
            tracemalloc.stop()

    for label, workers, count in (("100 jobs", 3, 100), ("500 jobs", 6, 500),
                                   ("500 jobs repeat", 6, 500)):
        try:
            metrics = stress(workers, count)
            record("Stress " + label, "pass", json.dumps(metrics, sort_keys=True))
        except Exception as exc:
            record("Stress " + label, "fail", type(exc).__name__)

    for module_name in ("requests", "mutagen", "urllib3", "certifi", "charset_normalizer", "idna"):
        try:
            module = importlib.import_module(module_name)
            record("Import " + module_name, "pass",
                   getattr(module, "__version__", getattr(module, "version_string", "available")))
        except ImportError:
            record("Import " + module_name, "fail", "Required diagnostic module unavailable")
        except Exception as exc:
            record("Import " + module_name, "fail", type(exc).__name__)

    def requests_prepare():
        import requests
        import certifi
        import ssl
        # No connection: exercise request building and CA-bundle readability.
        with requests.Session() as session:
            session.trust_env = False
            prepared = session.prepare_request(requests.Request("GET", "https://example.invalid/", params={"test": "offline"}))
            if prepared.url != "https://example.invalid/?test=offline":
                raise ValueError("prepared URL mismatch")
            ssl.create_default_context(cafile=certifi.where())
        return "Prepared request and loaded CA bundle; no network"
    check("Requests offline preparation", requests_prepare)

    try:
        from mutagen.mp3 import MP3
        from mutagen.id3 import ID3, TIT2
        from mutagen.flac import FLAC
    except ImportError:
        record("Mutagen MP3/FLAC tags", "fail", "Mutagen unavailable in APK")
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

def run_background():
    """Fixed 20-second heartbeat. No wake lock, service, network or audio access."""
    start = time.monotonic()
    ticks = []
    for _ in range(20):
        time.sleep(1)
        ticks.append(round((time.monotonic() - start) * 1000))
    gaps = [b-a for a, b in zip([0] + ticks[:-1], ticks)]
    return json.dumps(dict(python=sys.version.split()[0], machine=platform.machine(),
        checks=[dict(name="Python 20-second heartbeat", status="pass",
                     detail=f"{len(ticks)} ticks, max gap {max(gaps)} ms")],
        heartbeat_elapsed_ms=ticks[-1], heartbeat_max_gap_ms=max(gaps), heartbeat_ticks=len(ticks)))
