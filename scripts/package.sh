#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dd="$PWD/build/Package.noindex"
# Preserve the signing identity of the installed development build across rebuilds.
installed=/Applications/Linotype.app
requirement=""
permanent=no
if [[ "${LINOTYPE_PUBLIC:-0}" == 1 ]]; then
    case "${LINOTYPE_SIGN_IDENTITY:-}" in
        "") permanent=yes ;;
        "Developer ID Application"*) ;;
        *) echo "Public builds require Developer ID Application or the pinned Linotype certificate." >&2; exit 1 ;;
    esac
elif [[ -z "${LINOTYPE_SIGN_IDENTITY:-}" && -d "$installed" ]]; then
    details=$(codesign -dv --verbose=4 "$installed" 2>&1 || true)
    if grep -q '^Authority=Apple Development:' <<< "$details"; then
        LINOTYPE_SIGN_IDENTITY=$(sed -n 's/^Authority=Apple Development:/Apple Development:/p' <<< "$details")
        LINOTYPE_TEAM_ID=$(sed -n 's/^TeamIdentifier=//p' <<< "$details")
        requirement=$(codesign -dr - "$installed" 2>&1 | sed -n 's/^designated => //p')
        [[ -n "$requirement" ]] || exit 1
        echo 'Using the installed Apple Development identity for local testing.'
    fi
fi
signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO)
if [[ -n "${LINOTYPE_SIGN_IDENTITY:-}" ]]; then
    signing=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="${LINOTYPE_TEAM_ID:?Set LINOTYPE_TEAM_ID}" CODE_SIGN_IDENTITY="$LINOTYPE_SIGN_IDENTITY")
fi
xcodebuild -project linotype.xcodeproj -scheme linotype -configuration Release \
    -derivedDataPath "$dd" "${signing[@]}" build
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
if [[ "${permanent:-no}" == yes ]]; then
    bash scripts/sign-local.sh "$app"
fi
codesign --verify --deep --strict "$app"
if [[ -n "$requirement" ]]; then
    codesign --verify -R="$requirement" "$app"
fi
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
if [[ "${LINOTYPE_APPCAST:-0}" == 1 ]]; then
    bash scripts/appcast.sh
fi
