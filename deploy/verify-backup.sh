#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 1 ]] || { echo "usage: bash verify-backup.sh /path/to/cavey-backup" >&2; exit 2; }
cd -- "$1"
# Fixed filenames prevent arbitrary paths from an untrusted checksum file.
python3 - <<'PY'
import re
from pathlib import Path
lines=Path("SHA256SUMS").read_text().splitlines()
names={"db.dump","db.contents","media.tar","media.contents","README.txt"}
found=set()
for line in lines:
    m=re.fullmatch(r"[a-f0-9]{64}  ([A-Za-z0-9.]+)",line)
    if not m or m[1] not in names or m[1] in found: raise SystemExit("invalid checksum manifest")
    found.add(m[1])
if found!=names: raise SystemExit("missing backup components")
for name in names|{"SHA256SUMS"}:
    p=Path(name)
    if p.is_symlink() or not p.is_file(): raise SystemExit("invalid backup file: "+name)
PY
sha256sum --check SHA256SUMS
tar -tf media.tar >/dev/null
echo "Archive checks passed. Restore into an isolated PostgreSQL + media volume and run storage-verify before accepting."
