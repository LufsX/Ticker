#!/bin/bash
# Local packaging is offline. Apple timestamping and notarization require explicit opt-in.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/distribution"
app="$out/Ticker.app"
mkdir -p "$out" "$PWD/.build/tmp"
export TMPDIR="$PWD/.build/tmp"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
archive="$out/Ticker-$version.zip"
zip_app() {
    rm -f "$1"
    /usr/bin/ditto -c -k --keepParent --sequesterRsrc "$app" "$1"
}
stage() {
    make bundle
    rm -rf "$app"
    /usr/bin/ditto Ticker.app "$app"
    /usr/bin/codesign --verify --strict "$app"
}
case "${1:-local}" in
    local)
        stage
        zip_app "$out/Ticker-$version-local.zip"
        echo "Local ad-hoc archive only: $out/Ticker-$version-local.zip"
        ;;
    signed)
        : "${DEVELOPER_ID:?TODO: set to a Developer ID Application identity in the login keychain}"
        if [[ "$DEVELOPER_ID" != 'Developer ID Application: '* ]] || ! security find-identity -v -p codesigning | grep -Fq "\"$DEVELOPER_ID\""; then
            echo 'No matching Developer ID Application identity; no distribution archive created.' >&2; exit 1
        fi
        [[ "${ALLOW_APPLE_NETWORK:-0}" == 1 ]] || { echo 'Timestamping requires Apple network access; not signed.' >&2; exit 2; }
        stage
        /usr/bin/codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$app"
        /usr/bin/codesign --verify --strict "$app"
        zip_app "$archive"
        echo "Signed (not notarized): $archive"
        ;;
    notarize)
        : "${NOTARY_PROFILE:?TODO: configure a notarytool keychain profile}"
        [[ "${ALLOW_APPLE_NETWORK:-0}" == 1 ]] || { echo 'Not submitted. Set ALLOW_APPLE_NETWORK=1 explicitly on the release host.' >&2; exit 2; }
        [[ -d "$app" ]] || { echo 'Run the signed stage first.' >&2; exit 1; }
        /usr/bin/codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
        zip_app "$archive"
        reply="$out/notarization.json"
        xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$reply"
        [[ "$(plutil -extract status raw -o - "$reply")" == Accepted ]] || { echo "Not accepted. See $reply" >&2; exit 1; }
        xcrun stapler staple "$app"
        xcrun stapler validate "$app"
        spctl --assess --type execute -v "$app"
        zip_app "$archive"
        shasum -a 256 "$archive" | tee "$archive.sha256"
        ;;
    *) echo 'Usage: Scripts/release.sh local|signed|notarize' >&2; exit 2 ;;
esac
