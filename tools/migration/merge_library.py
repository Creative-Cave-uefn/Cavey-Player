#!/usr/bin/env python3
"""Three-way merge of Cavey's library.json for the catch-up import.

base   — library.json as it was imported to the server (the first export)
server — library.json on the server now (edits made in the server builds)
drive  — library.json on Google Drive now (edits made in 0.4.5 until the switch)

Both sides' changes are kept. Maps merge key by key (a key deleted on one side
and untouched on the other is deleted); lists of objects with an "id" merge by
id; other lists merge as ordered sets. When both sides changed the same value
differently, the server wins: it holds the newest edits of the person switching.

usage: merge_library.py BASE SERVER DRIVE OUT
"""
import json
import sys

_MISSING = object()


def merge(base, ours, theirs, path="", conflicts=None):
    if conflicts is None:
        conflicts = []
    if ours == theirs:
        return ours
    if base == ours:
        return theirs
    if base == theirs:
        return ours
    if isinstance(ours, dict) and isinstance(theirs, dict):
        b = base if isinstance(base, dict) else {}
        out = {}
        for k in list(ours.keys()) + [k for k in theirs.keys() if k not in ours]:
            v = merge(b.get(k, _MISSING), ours.get(k, _MISSING), theirs.get(k, _MISSING), f"{path}/{k}", conflicts)
            if v is not _MISSING:
                out[k] = v
        return out
    if isinstance(ours, list) and isinstance(theirs, list):
        b = base if isinstance(base, list) else []
        return _merge_list(b, ours, theirs, path, conflicts)
    conflicts.append(path)
    return ours


def _ids(items):
    if items and all(isinstance(x, dict) and "id" in x for x in items):
        return {x["id"]: x for x in items}
    return None


def _merge_list(base, ours, theirs, path, conflicts):
    bo, oo, to = _ids(base) if base else {}, _ids(ours), _ids(theirs)
    if oo is not None and to is not None and bo is not None:
        out = []
        for x in ours:
            v = merge(bo.get(x["id"], _MISSING), x, to.get(x["id"], _MISSING), f"{path}[{x['id']}]", conflicts)
            if v is not _MISSING:
                out.append(v)
        for x in theirs:
            if x["id"] not in oo and x["id"] not in bo:
                out.append(x)  # added on Drive
        return out
    # ordered set: keep ours, drop what Drive removed, append what Drive added
    key = lambda x: json.dumps(x, sort_keys=True, ensure_ascii=False)
    bk, tk = {key(x) for x in base}, {key(x) for x in theirs}
    out, seen = [], set()
    for x in ours:
        k = key(x)
        if (k in bk and k not in tk) or k in seen:
            continue
        out.append(x)
        seen.add(k)
    ok = {key(x) for x in ours}
    for x in theirs:
        k = key(x)
        if k not in bk and k not in ok and k not in seen:
            out.append(x)
            seen.add(k)
    return out


def main(argv):
    if len(argv) != 5:
        print(__doc__)
        return 2
    load = lambda p: json.load(open(p, encoding="utf-8"))
    base, server, drive = load(argv[1]), load(argv[2]), load(argv[3])
    conflicts = []
    out = merge(base, server, drive, "", conflicts)
    with open(argv[4], "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    for top in ("tracks", "likes", "playlists"):
        n = lambda d: len(d.get(top, ())) if isinstance(d, dict) else 0
        print(f"{top}: base {n(base)}, server {n(server)}, drive {n(drive)} -> merged {n(out)}")
    print(f"conflicts resolved for the server: {len(conflicts)}")
    for c in conflicts[:20]:
        print("  ", c)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
