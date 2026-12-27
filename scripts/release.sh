#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
APP_NAME="Stereo Bridge.app"
ZIP="$ROOT/website/Stereo-Bridge.zip"

usage() {
    cat <<USAGE
Usage: ${0##*/} [--notarize]

Builds the app for Apple silicon and Intel and writes website/Stereo-Bridge.zip.

--notarize  Sign with Developer ID and have Apple notarize the app, so that it
            opens without a security override. Needs a paid Apple Developer
            account and these variables:
              ASC_KEY_ID      App Store Connect API key ID
              ASC_ISSUER_ID   App Store Connect API issuer ID
              ASC_KEY_PATH    Path to the API key's .p8 file

Optional:
  WEBSITE_URL     https address of the website, for the app's Help menu
  SIGN_IDENTITY   Default: "Developer ID Application"
USAGE
}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

NOTARIZE=false
case "$#:${1:-}" in
    0:) ;;
    1:--notarize) NOTARIZE=true ;;
    1:--help | 1:-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

WEBSITE_URL="${WEBSITE_URL:-}"
WEBSITE_URL="${WEBSITE_URL%/}"
if [[ -n "$WEBSITE_URL" && "$WEBSITE_URL" != https://* ]]; then
    fail "WEBSITE_URL must start with https://"
fi
if [[ "$NOTARIZE" == true ]]; then
    for name in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
        [[ -n "${!name:-}" ]] || fail "Set $name. Run ${0##*/} --help for details."
    done
    [[ -f "$ASC_KEY_PATH" ]] || fail "No API key file at $ASC_KEY_PATH"
fi

"$ROOT/scripts/build-app.sh" --universal

STAGE="$(mktemp -d "$ROOT/dist/.release.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME"
ditto "$ROOT/dist/$APP_NAME" "$APP"
xattr -cr "$APP"
if [[ -n "$WEBSITE_URL" ]]; then
    plutil -replace StereoBridgeWebsite -string "$WEBSITE_URL" "$APP/Contents/Info.plist"
fi

if [[ "$NOTARIZE" == true ]]; then
    codesign --force --options runtime --timestamp --entitlements "$ROOT/Packaging/Direct.entitlements" \
        --sign "${SIGN_IDENTITY:-Developer ID Application}" "$APP"
else
    codesign --force --sign - "$APP"
fi
codesign --verify --all-architectures --strict --verbose=2 "$APP"

if [[ "$NOTARIZE" == true ]]; then
    ditto -c -k --keepParent "$APP" "$STAGE/notarize.zip"
    # notarytool can exit 0 for a rejected build, so check the status too.
    AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
    xcrun notarytool submit "$STAGE/notarize.zip" "${AUTH[@]}" --wait --output-format json >"$STAGE/notary.json" \
        || { cat "$STAGE/notary.json" >&2; fail "Notarization did not finish."; }
    if [[ "$(plutil -extract status raw "$STAGE/notary.json")" != "Accepted" ]]; then
        xcrun notarytool log "$(plutil -extract id raw "$STAGE/notary.json")" "${AUTH[@]}" >&2
        fail "Apple rejected the build. See the log above."
    fi
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
fi

ditto -c -k --keepParent "$APP" "$STAGE/Stereo-Bridge.zip"
mv "$STAGE/Stereo-Bridge.zip" "$ZIP"
printf 'Created %s\n' "$ZIP"
