#!/bin/bash
# Build MacsteamApp and package it into macSteam Config.app, ad-hoc signed.
set -euo pipefail

cd "$(dirname "$0")"

APP="macSteam Config.app"
BIN_NAME="MacsteamApp"
BUNDLE_ID="com.macsteam.app"
ICON_SRC="AppIcon.icns"

# Build the native tools from the same source as the Swift package.
export CLOUDREDIRECT_SOURCE="${CLOUDREDIRECT_SOURCE:-$PWD/../vendor/CloudRedirect}"
if [[ ! -f "$CLOUDREDIRECT_SOURCE/ui-macos/Package.swift" ]]; then
    echo "Missing the bundled CloudRedirect sources. Check CLOUDREDIRECT_SOURCE." >&2
    exit 1
fi
if [[ -z "${CLOUDREDIRECT_BUILD:-}" ]]; then
    if [[ ! -f "$CLOUDREDIRECT_SOURCE/../dobby/CMakeLists.txt" ]]; then
        echo "Run make at the macSteam repository root to prepare the pinned Dobby sources." >&2
        exit 1
    fi
    export CLOUDREDIRECT_BUILD="$PWD/../out/cloudredirect"
    cmake -S "$CLOUDREDIRECT_SOURCE" -B "$CLOUDREDIRECT_BUILD" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64
    cmake --build "$CLOUDREDIRECT_BUILD" --parallel "${CLOUD_JOBS:-4}" \
        --target cloud_redirect_cli cloud_redirect_credentials cloud760_tool
fi

if [ ! -f "$ICON_SRC" ]; then
    swift make_icon.swift
fi

# Always pull the latest LiquidGlassCPP main commit when building releases/updates
# (gracefully falling back to Package.resolved if building offline).
swift package update liquidglasscpp || echo "warning: could not refresh liquidglasscpp; using Package.resolved" >&2

swift build -c release -j "${SWIFT_JOBS:-4}" -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Frameworks"

cp ".build/release/$BIN_NAME" "$APP/Contents/MacOS/$BIN_NAME"
cp ".build/release/AchievementUploader" "$APP/Contents/MacOS/AchievementUploader"
# Keep the distributed executables independent of the local build directory.
for executable in "$APP/Contents/MacOS/$BIN_NAME" "$APP/Contents/MacOS/AchievementUploader"; do
    xcrun strip -S -x "$executable"
    while IFS= read -r path; do
        case "$path" in
            /Applications/Xcode*|/var/run/com.apple.security.cryptexd/*)
                install_name_tool -delete_rpath "$path" "$executable"
                ;;
        esac
    done < <(otool -l "$executable" | awk '/cmd LC_RPATH/ {getline; getline; sub(/^ *path /,""); sub(/ \(offset.*$/,""); print}')
done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/$BIN_NAME"
codesign --force --sign - "$APP/Contents/MacOS/AchievementUploader"
cp "$ICON_SRC" "$APP/Contents/Resources/AppIcon.icns"
cp -R ".build/release/MacsteamApp_MacsteamApp.bundle" "$APP/Contents/Resources/"
cp -R ".build/release/LiquidGlassCPP_LiquidGlassMetal.bundle" "$APP/Contents/Resources/"

RES_BUNDLE=".build/release/${BIN_NAME}_${BIN_NAME}.bundle"
if [ -d "$RES_BUNDLE" ]; then
    rm -rf "$APP/Contents/Resources/$(basename "$RES_BUNDLE")"
    cp -R "$RES_BUNDLE" "$APP/Contents/Resources/"
else
    echo "warning: $RES_BUNDLE missing -- store button script not bundled" >&2
fi

# Built by the top-level Makefile (make rebuild).
DYLIB_SRC="../out/macsteam.dylib"
MS_VERSION=$(sed -n 's/.*MACSTEAM_VERSION[[:space:]]*"\(.*\)".*/\1/p' ../src/version.h)
if [ -f "$DYLIB_SRC" ]; then
    cp "$DYLIB_SRC" "$APP/Contents/Resources/macsteam.dylib"
    printf '%s' "$MS_VERSION" > "$APP/Contents/Resources/macsteam.dylib.version"
else
    echo "warning: $DYLIB_SRC missing -- Install pane will report no payload" >&2
fi

SIG_SRC="../signatures"
if [ -d "$SIG_SRC" ]; then
    cp -R "$SIG_SRC" "$APP/Contents/Resources/signatures"
else
    echo "warning: $SIG_SRC missing -- hooks won't resolve without signatures" >&2
fi

if [ -f "$APP/Contents/Resources/macsteam.dylib" ]; then
    python3 - "$PWD/.." "$APP/Contents/Resources/signatures" "$MS_VERSION" "$APP/Contents/Resources/macsteam-runtime-manifest.json" <<'PY'
import hashlib, json, os, sys

repo_root, staged_sigs, version, out_path = sys.argv[1:5]
h = hashlib.sha256()

fixed_inputs = [
    ("Makefile", os.path.join(repo_root, "Makefile")),
    ("vendor/cJSON.c", os.path.join(repo_root, "vendor/cJSON.c")),
    ("vendor/cJSON.h", os.path.join(repo_root, "vendor/cJSON.h")),
]
for rel, full in fixed_inputs:
    if os.path.isfile(full):
        data = open(full, "rb").read()
        h.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)

# Exclude src/version.h because release version bumps change MACSTEAM_VERSION even
# when no macsteam.dylib code or Steam signatures changed.
src_root = os.path.join(repo_root, "src")
src_files = []
for root, dirs, files in os.walk(src_root):
    dirs.sort()
    for fname in sorted(files):
        if fname == ".DS_Store":
            continue
        full = os.path.join(root, fname)
        if os.path.isfile(full):
            rel = os.path.relpath(full, repo_root).replace(os.sep, "/")
            if rel == "src/version.h":
                continue
            src_files.append((rel, full))
for rel, full in sorted(src_files):
    data = open(full, "rb").read()
    h.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)

if os.path.isdir(staged_sigs):
    sig_files = []
    for root, dirs, files in os.walk(staged_sigs):
        dirs.sort()
        for fname in sorted(files):
            if fname == ".DS_Store":
                continue
            full = os.path.join(root, fname)
            if os.path.isfile(full):
                rel = "signatures/" + os.path.relpath(full, staged_sigs).replace(os.sep, "/")
                sig_files.append((rel, full))
    for rel, full in sorted(sig_files):
        data = open(full, "rb").read()
        h.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)

manifest = {"version": version, "sourceHash": h.hexdigest()}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
PY
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>macSteam Config</string>
    <key>CFBundleDisplayName</key>     <string>macSteam Config</string>
    <key>CFBundleIdentifier</key>      <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>      <string>$BIN_NAME</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.8.3.17</string>
    <key>CFBundleVersion</key>         <string>29</string>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.utilities</string>
    <key>NSRemovableVolumesUsageDescription</key> <string>macSteam installs and removes game fixes in game folders on external drives.</string>
    <key>NSNetworkVolumesUsageDescription</key> <string>macSteam installs and removes game fixes in game folders on network drives.</string>
    <key>NSDesktopFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep on the Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep in Documents.</string>
    <key>NSDownloadsFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep in Downloads.</string>
    <key>NSHumanReadableCopyright</key> <string>© 2026 Selectively11</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key> <true/>
        <key>NSExceptionDomains</key>
        <dict>
            <!-- LuaTools' public source checker is HTTP-only. -->
            <key>167.235.229.108</key>
            <dict>
                <key>NSExceptionAllowsInsecureHTTPLoads</key> <true/>
            </dict>
        </dict>
    </dict>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>SUFeedURL</key>               <string>https://github.com/ElfariaKensington/macsteam/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>           <string>IYXTMGpW+XaL0IOPtN7cbsUpAeKRHAWt9FOln2qgVzU=</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>    <string>com.macsteam.achievements</string>
            <key>CFBundleURLSchemes</key> <array><string>macsteam</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

SPARKLE_FW=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ -d "$SPARKLE_FW" ]; then
    cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
else
    echo "warning: Sparkle.framework not found -- auto-update disabled at runtime" >&2
fi

echo "APPL????" > "$APP/Contents/PkgInfo"

python3 bundle_luatools.py "$APP/Contents/Resources"
bash stage_cloud.sh "$APP/Contents/Resources"

touch "$APP"

codesign -fs - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP"
codesign -dv "$APP" 2>&1 | head -3 || true
