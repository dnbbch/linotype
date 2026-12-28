#!/bin/bash
# Sign a staged bundle only. Never change system trust or create a replacement key.
set -euo pipefail
app=${1:?Expected a staged application}
keychain="$HOME/Library/Application Support/Linotype Signing/Linotype.keychain-db"
fingerprint=23278EFBDBC4F75C7B65E064F77E93C7AB84C525
[[ -f "$keychain" ]] || { echo "Missing Linotype signing keychain" >&2; exit 1; }
identifier=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
case "$identifier" in
    com.linotype.app|com.linotype.signingtest) ;;
    *) echo "Unexpected bundle identifier" >&2; exit 1 ;;
esac
# Keep the password out of process arguments. The stored password is hex.
password=$(security find-generic-password -a "$USER" -s 'Linotype Signing Test Keychain' -w)
[[ "$password" =~ ^[0-9a-f]{64}$ ]] || exit 1
printf 'unlock-keychain -p %s "%s"\n' "$password" "$keychain" | security -i >/dev/null
unset password
trap 'security lock-keychain "$keychain"' EXIT
codesign --keychain "$keychain" --force --timestamp=none --sign "$fingerprint" "$app"
codesign --verify --deep --strict -R="identifier \"$identifier\" and certificate leaf = H\"$fingerprint\"" "$app"
