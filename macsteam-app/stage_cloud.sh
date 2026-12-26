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
cp "$source_dir/LICENSE" "$source_dir/UPSTREAM.md" "$source_dir/licenses/Dobby-Apache-2.0.txt" \
    "$resources/licenses/CloudRedirect/"
