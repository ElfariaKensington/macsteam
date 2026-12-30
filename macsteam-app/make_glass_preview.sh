#!/bin/bash
# Build a second copy without claiming the installed app's URL scheme or background bridge.
set -eu
cd "$(dirname "$0")"
app="${1:-$PWD/macSteam Glass.app}"
if [[ -e "$app" ]]; then
    echo "Select a new destination for the preview." >&2
    exit 1
fi
swift package update liquidglasscpp || echo "warning: could not refresh liquidglasscpp; using Package.resolved" >&2
swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
build=".build/release"
dst="$app/Contents"
mkdir -p "$dst/MacOS" "$dst/Frameworks" "$dst/Resources"
cp Info.plist "$dst/"
plutil -replace CFBundleIdentifier -string com.macsteam.sequoia.preview "$dst/Info.plist"
plutil -remove CFBundleURLTypes "$dst/Info.plist"
cp "$build/MacsteamApp" "$build/AchievementUploader" "$dst/MacOS/"
cp AppIcon.icns "$dst/Resources/"
ditto "$build/MacsteamApp_MacsteamApp.bundle" "$dst/Resources/MacsteamApp_MacsteamApp.bundle"
ditto "$build/LiquidGlassCPP_LiquidGlassMetal.bundle" "$dst/Resources/LiquidGlassCPP_LiquidGlassMetal.bundle"
ditto "$build/Sparkle.framework" "$dst/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$dst/MacOS/MacsteamApp"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
