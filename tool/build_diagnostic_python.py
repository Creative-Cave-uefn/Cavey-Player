"""Build the fixed pure-Python diagnostic asset on the build host."""
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LOCK = ROOT / "tool/android/diagnostic-requirements.txt"


def build(output):
    output = Path(output).resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        subprocess.run([
            sys.executable, "-m", "pip", "--isolated", "download",
            "--disable-pip-version-check", "--index-url", "https://pypi.org/simple",
            "--only-binary=:all:", "--no-deps", "--platform", "any",
            "--implementation", "py", "--abi", "none", "--python-version", "3.13",
            "--dest", str(work), "-r", str(LOCK),
        ], check=True)
        expected = sum(bool(line.strip()) and not line.lstrip().startswith("#")
                       for line in LOCK.read_text(encoding="utf-8").splitlines())
        wheels = sorted(work.glob("*.whl"))
        if len(wheels) != expected or any(not p.name.endswith("-none-any.whl") for p in wheels):
            raise RuntimeError("Expected only the locked universal wheels")
        entries = {}
        for wheel in wheels:
            with zipfile.ZipFile(wheel) as archive:
                for info in archive.infolist():
                    if info.is_dir():
                        continue
                    name = info.filename
                    p = PurePosixPath(name)
                    if p.is_absolute() or ".." in p.parts or "\\" in name:
                        raise ValueError("Invalid wheel path")
                    if p.parts[0].endswith(".data"):
                        # Wheels may ship command-line tools and manual pages.
                        # Neither is needed by the fixed in-process diagnostic.
                        if (p.parts[1:4] == ("data", "share", "man")
                                or p.parts[1:2] == ("scripts",)):
                            continue
                        raise ValueError("Unsupported wheel data layout: " + name)
                    if p.suffix.lower() in (".so", ".dll", ".pyd", ".dylib", ".pth"):
                        raise ValueError("Unsupported native file: " + name)
                    if name in entries:
                        raise ValueError("Duplicate wheel entry: " + name)
                    entries[name] = archive.read(info)
        # A stable zip path is retained in Android's private code cache for
        # modules already imported into the shared embedded Python process.
        temporary = output.with_suffix(".tmp")
        try:
            with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                for name, data in sorted(entries.items()):
                    archive.writestr(name, data)
            os.replace(temporary, output)
        finally:
            temporary.unlink(missing_ok=True)
        print(f"Diagnostic Python asset: {len(wheels)} wheels, {output.stat().st_size} bytes")


if __name__ == "__main__":
    build(sys.argv[1])
