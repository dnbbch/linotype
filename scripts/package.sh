#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dd="$PWD/build/Package.noindex"
xcodebuild -project linotype.xcodeproj -scheme linotype -configuration Release \
    -derivedDataPath "$dd" CODE_SIGNING_ALLOWED=NO build
bash Tests/run.sh "$dd"
bash Tests/input-smoke.sh "$dd" --fields
stage=$(mktemp -d "$dd/stage.XXXXXX")
mount="$stage/mount"
mounted=no
cleanup() {
    if [[ "$mounted" = yes ]]; then hdiutil detach "$mount" || return; fi
    rm -r "$stage"
}
trap cleanup EXIT
app="$stage/Linotype.app"
ditto "$dd/Build/Products/Release/linotype.app" "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="Linotype-$version.dmg"
codesign --force --timestamp=none --sign - "$app"
uvx --from dmgbuild==2.0.0 dmgbuild -s scripts/dmg.py -D "app=$app" "Linotype → Программы" "$stage/$name"
hdiutil verify "$stage/$name"
mkdir "$mount"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$stage/$name"
mounted=yes
test "$(readlink "$mount/Applications")" = /Applications
test -s "$mount/.DS_Store"
codesign --verify --deep --strict "$mount/Linotype.app"
archs=$(lipo -archs "$mount/Linotype.app/Contents/MacOS/linotype")
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
hdiutil detach "$mount"
mounted=no
mv "$stage/$name" build/
(cd build && shasum -a 256 "$name" | tee "$name.sha256")
