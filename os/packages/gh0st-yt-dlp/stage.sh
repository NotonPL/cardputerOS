#!/bin/bash
set -euo pipefail

: "${YT_DLP_WHEEL:?os/lock.json must pin the yt-dlp wheel}"
: "${YT_DLP_VERSION:?os/lock.json must pin the yt-dlp version}"
: "${SOURCE_DATE_EPOCH:?build must set SOURCE_DATE_EPOCH}"
dest=$1/usr/local/bin/yt-dlp

# Build a zipapp from the upstream wheel, with yt-dlp's update hint changed
# to point at Gh0st OS updates. The system copy is root-owned; apps must not
# attempt to replace it from their sandbox.
python3 - "$YT_DLP_WHEEL" "$dest" "$SOURCE_DATE_EPOCH" "$YT_DLP_VERSION" <<'PY'
import os
import re
import stat
import sys
import tempfile
import time
import zipfile

wheel, output, epoch, expected = sys.argv[1:]
epoch = int(epoch)
with zipfile.ZipFile(wheel) as source:
    names = source.namelist()
    version_files = [name for name in names if name.endswith(".dist-info/METADATA")]
    if len(version_files) != 1:
        raise SystemExit("yt-dlp wheel has no unique package metadata")
    metadata = source.read(version_files[0]).decode("utf-8", "replace")
    if f"Version: {expected}\n" not in metadata:
        raise SystemExit(f"yt-dlp wheel version does not match {expected}")

    files = {
        name: source.read(name)
        for name in names
        if name.startswith("yt_dlp/") and not name.endswith("/")
    }
    version_py = files.get("yt_dlp/version.py", b"").decode("utf-8")
    if not re.search(r"^VARIANT = ['\"]pip['\"]$", version_py, re.M):
        raise SystemExit("unexpected yt-dlp wheel variant")
    version_py = re.sub(r"^VARIANT = ['\"]pip['\"]$", "VARIANT = 'zip'", version_py, flags=re.M)
    version_py, count = re.subn(
        r"^UPDATE_HINT = .+$",
        "UPDATE_HINT = 'This system copy is managed by Gh0st OS; update it through System Updates'",
        version_py,
        flags=re.M,
    )
    if count != 1:
        raise SystemExit("unexpected yt-dlp wheel update hint")
    files["yt_dlp/version.py"] = version_py.encode("utf-8")
    license_files = [name for name in names if name.endswith(".dist-info/licenses/LICENSE")]
    if len(license_files) != 1:
        raise SystemExit("yt-dlp wheel has no unique license")
    license_text = source.read(license_files[0])

if "yt_dlp/__main__.py" not in files or "yt_dlp/version.py" not in files:
    raise SystemExit("yt-dlp wheel is missing its executable module or version")
files["__main__.py"] = b"from yt_dlp import main\nmain()\n"

os.makedirs(os.path.dirname(output), exist_ok=True)
with tempfile.NamedTemporaryFile(dir=os.path.dirname(output), delete=False) as f:
    temporary = f.name
try:
    # zipapp-compatible shebang, then a deterministic compressed archive.
    with open(temporary, "wb") as raw:
        raw.write(b"#!/usr/bin/env python3\n")
        with zipfile.ZipFile(raw, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            timestamp = time.gmtime(min(max(epoch, 315532800), 4354819198))[:6]
            for name, data in sorted(files.items()):
                entry = zipfile.ZipInfo(name, timestamp)
                entry.compress_type = zipfile.ZIP_DEFLATED
                entry.external_attr = (stat.S_IFREG | 0o644) << 16
                archive.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    os.chmod(temporary, 0o755)
    os.replace(temporary, output)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)

license_path = os.path.join(os.path.dirname(output), "..", "share", "doc", "gh0st-yt-dlp", "copyright")
os.makedirs(os.path.dirname(license_path), exist_ok=True)
with open(license_path, "wb") as f:
    f.write(license_text)
PY

actual=$("$dest" --version)
[ "$actual" = "$YT_DLP_VERSION" ] || {
    echo "yt-dlp: expected $YT_DLP_VERSION, got $actual" >&2
    exit 1
}
# Confirm it is recognized as a zipapp, but directs updates to the OS.
python3 - "$dest" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import yt_dlp.update
if yt_dlp.update.detect_variant() != "zip":
    raise SystemExit("yt-dlp package is not a recognized zipapp")
if "Gh0st OS" not in yt_dlp.update.is_non_updateable():
    raise SystemExit("yt-dlp does not direct users to Gh0st OS updates")
PY
