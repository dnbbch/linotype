#!/bin/bash
# Prepare GitHub Release assets locally. Never upload or modify a published release.
set -euo pipefail
cd "$(dirname "$0")/.."
dd="$PWD/build/Package.noindex"
tools="$dd/SourcePackages/artifacts/sparkle/Sparkle/bin"
plist="$dd/Build/Products/Release/linotype.app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
account=$(plutil -extract CFBundleIdentifier raw "$plist")
key=$(plutil -extract SUPublicEDKey raw "$plist")
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$key" ]] || {
    echo 'The Sparkle signing key does not match the application.' >&2
    exit 1
}
stage=$(mktemp -d "$dd/feed.XXXXXX")
trap 'rm -r "$stage"' EXIT
name="Linotype-$version.dmg"
(cd build && shasum -a 256 -c "$name.sha256")
cp "build/$name" "$stage/"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "https://github.com/dnbbch/linotype/releases/download/v$version/" "$stage"
feed="$stage/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
signature=$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --account "$account" --verify "$stage/$name" "$signature"
[[ "$(xmllint --xpath 'string(/rss/channel/item/*[local-name()="version"])' "$feed")" == "$(plutil -extract CFBundleVersion raw "$plist")" ]]
mv "$feed" build/appcast.xml
