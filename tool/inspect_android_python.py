"""Report actual native Python runtime entries without extracting APK data."""
import re
import sys
import zipfile


def main():
    with zipfile.ZipFile(sys.argv[1]) as apk:
        entries = sorted(
            name for name in apk.namelist()
            if re.fullmatch(r"lib/[^/]+/[^/]+\.so", name)
            and ("python" in name.lower() or "chaquopy" in name.lower())
        )
        python_assets = sum(
            name.startswith("assets/") and
            ("chaquopy" in name.lower() or "python" in name.lower())
            for name in apk.namelist()
        )
    print("### Embedded Python inventory (static APK inspection)")
    print(f"Python-related asset entries: {python_assets}")
    if not entries:
        print("No matching native library names found. Runtime availability is unconfirmed.")
    else:
        for name in entries:
            print(f"- `{name}`")
        arm64 = any(name.startswith("lib/arm64-v8a/") for name in entries)
        print(f"ARM64 Python-related native entries: {'present' if arm64 else 'not detected'}")
    print("This inventory is not an on-device import or execution test.")


if __name__ == "__main__":
    main()
