#!/bin/bash
set -euo pipefail
version=${1:?missing version}
[[ $version =~ ^[0-9]+(\.[0-9]+)+$ ]]
archive="macSteam-$version.dmg"
tools=${SPARKLE_BIN:-macsteam-app/.build/artifacts/sparkle/Sparkle/bin}
mount=$(mktemp -d)
trap 'hdiutil detach "$mount" >/dev/null || true; rmdir "$mount"' EXIT
hdiutil verify "$archive" >/dev/null
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$archive" >/dev/null
app="$mount/macSteam Config.app"
codesign --verify --deep --strict "$app"
field() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
repo=https://github.com/ElfariaKensington/macsteam/releases
[[ $(field CFBundleShortVersionString) == "$version" ]]
[[ $(field SUFeedURL) == "$repo/latest/download/appcast.xml" ]]
build=$(field CFBundleVersion)
[[ $build =~ ^[0-9]+$ ]]
if [[ -n ${SPARKLE_PRIVATE_KEY:-} ]]; then
    signature=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$tools/sign_update" -f - -p "$archive")
else
    keyfile="$HOME/Library/Application Support/macSteam Release/sparkle.ed25519"
    [[ -s "$keyfile" ]] || { echo "Missing Sparkle signing key" >&2; exit 1; }
    signature=$("$tools/sign_update" -f "$keyfile" -p "$archive")
fi
swift scripts/verify-update.swift "$archive" "$(field SUPublicEDKey)" "$signature"
cat > appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>macSteam Config</title>
    <item>
      <title>Version $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %T +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(field LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <enclosure url="$repo/download/v$version/$archive" length="$(stat -f %z "$archive")"
                 type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout appcast.xml
