#!/bin/bash
# Stage the native CloudRedirect runtime only. The UI is linked into MacsteamApp.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source_dir="${CLOUDREDIRECT_SOURCE:-$here/../vendor/CloudRedirect}"
build_dir="${CLOUDREDIRECT_BUILD:-$source_dir/build-macos}"
resources="${1:?Pass the app Resources directory}"
test -d "$resources"
for name in cloud_redirect.dylib cloud_redirect_cli cloud_redirect_credentials cloud760_tool; do
    if [[ ! -x "$build_dir/$name" ]]; then
        echo "Missing $name. Build the CloudRedirect arm64 runtime first or set CLOUDREDIRECT_BUILD." >&2
        exit 1
    fi
    lipo -verify_arch arm64 "$build_dir/$name"
done
plutil -lint "$build_dir/CloudClients.plist"
install -m 644 "$build_dir/CloudClients.plist" "$resources/CloudClients.plist"
mkdir -p "$resources/runtime" "$resources/licenses/CloudRedirect"
for name in cloud_redirect.dylib cloud_redirect_cli cloud_redirect_credentials cloud760_tool; do
    install -m 755 "$build_dir/$name" "$resources/runtime/$name"
    codesign --force --sign - "$resources/runtime/$name"
    codesign --verify --strict "$resources/runtime/$name"
done
python3 - "$source_dir" "$here/../Makefile" "$resources/CloudClients.plist" "$resources/runtime/runtime-manifest.json" <<'PY'
import hashlib, json, os, re, sys

source_dir, makefile_path, clients_plist, out_path = sys.argv[1:5]
version_props = open(os.path.join(source_dir, "Version.props"), "r", encoding="utf-8").read()
ver_m = re.search(r"<ReleaseVersion>([^<]+)</ReleaseVersion>", version_props)
pre_m = re.search(r"<ReleasePrerelease>([^<]*)</ReleasePrerelease>", version_props)
version = (ver_m.group(1).strip() if ver_m else "0.0.0") + (pre_m.group(1).strip() if pre_m else "")

h = hashlib.sha256()
fixed_inputs = [
    ("Version.props", os.path.join(source_dir, "Version.props")),
    ("CMakeLists.txt", os.path.join(source_dir, "CMakeLists.txt")),
    ("cmake/macos.cmake", os.path.join(source_dir, "cmake/macos.cmake")),
    ("scripts/macos/desktop_clients.py", os.path.join(source_dir, "scripts/macos/desktop_clients.py")),
    ("CloudClients.plist", clients_plist),
]
for rel, full in fixed_inputs:
    if os.path.isfile(full):
        data = open(full, "rb").read()
        h.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)

src_root = os.path.join(source_dir, "src")
src_files = []
for root, dirs, files in os.walk(src_root):
    dirs.sort()
    for fname in sorted(files):
        if fname == ".DS_Store":
            continue
        full = os.path.join(root, fname)
        if os.path.isfile(full):
            rel = os.path.relpath(full, source_dir).replace(os.sep, "/")
            src_files.append((rel, full))
for rel, full in sorted(src_files):
    data = open(full, "rb").read()
    h.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)

if os.path.isfile(makefile_path):
    mk = open(makefile_path, "r", encoding="utf-8").read()
    dm = re.search(r"^DOBBY_REV\s*:=\s*(\S+)", mk, re.M)
    if dm:
        h.update(b"DOBBY_REV\0" + dm.group(1).encode("utf-8") + b"\0")

manifest = {"version": version, "sourceHash": h.hexdigest()}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
PY
cp "$source_dir/LICENSE" "$source_dir/UPSTREAM.md" "$source_dir/licenses/Dobby-Apache-2.0.txt" \
    "$resources/licenses/CloudRedirect/"
