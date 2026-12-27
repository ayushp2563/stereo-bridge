#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
APP_NAME="Stereo Bridge.app"
OUT="$ROOT/dist/release"

usage() {
    cat <<EOF
Usage: ${0##*/} direct [--test]
       ${0##*/} app-store [--test | --upload]

direct      Sign with Developer ID, notarize, staple, and zip for a website download.
app-store   Sign for the Mac App Store, package, and validate with Apple.
            --upload also sends the build to App Store Connect. It does not
            submit the app for review.
--test      Sign locally with the same entitlements and skip everything that
            needs an Apple account. Do not distribute the result.

Environment (required unless --test):
  WEBSITE_URL           https address with privacy.html and support.html
  ASC_KEY_ID            App Store Connect API key ID
  ASC_ISSUER_ID         App Store Connect API issuer ID
  ASC_KEY_PATH          Path to the API key's .p8 file
  PROVISIONING_PROFILE  Mac App Store profile (app-store only)

Optional, when the keychain holds more than one match:
  SIGN_IDENTITY         Default: "Developer ID Application" or "Apple Distribution"
  INSTALLER_IDENTITY    Default: "3rd Party Mac Developer Installer"
EOF
}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

CHANNEL="${1:-}"
MODE="${2:-}"
case "$CHANNEL:$MODE" in
    --help: | -h:) usage; exit 0 ;;
    direct: | direct:--test | app-store: | app-store:--test | app-store:--upload) ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# -le 2 ]] || { usage >&2; exit 2; }

WEBSITE_URL="${WEBSITE_URL:-}"
WEBSITE_URL="${WEBSITE_URL%/}"
if [[ -n "$WEBSITE_URL" && "$WEBSITE_URL" != https://* ]]; then
    fail "WEBSITE_URL must start with https://"
fi
if [[ "$MODE" != "--test" ]]; then
    for name in WEBSITE_URL ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
        [[ -n "${!name:-}" ]] || fail "Set $name. Run ${0##*/} --help for details."
    done
    [[ -f "$ASC_KEY_PATH" ]] || fail "No API key file at $ASC_KEY_PATH"
    if [[ "$CHANNEL" == "app-store" ]]; then
        [[ -f "${PROVISIONING_PROFILE:-}" ]] || fail "Set PROVISIONING_PROFILE to the Mac App Store profile."
    fi
    # Both pages are linked from the app, and App Review opens them.
    for page in privacy.html support.html; do
        html="$(curl --fail --silent --show-error --location "$WEBSITE_URL/$page")" \
            || fail "$WEBSITE_URL/$page is not reachable."
        if [[ "$html" == *YOUR_NAME* || "$html" == *YOUR_EMAIL* ]]; then
            fail "$WEBSITE_URL/$page still has YOUR_NAME or YOUR_EMAIL in it."
        fi
    done
fi

"$ROOT/scripts/build-app.sh" --universal

mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/.$CHANNEL.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME"
ditto "$ROOT/dist/$APP_NAME" "$APP"
PLIST="$APP/Contents/Info.plist"

# App Store Connect checks these keys, which Xcode adds only to its own targets.
XCODE_VERSION="$(xcodebuild -version | awk 'NR == 1 { print $2 }')"
IFS=. read -r major minor patch <<<"$XCODE_VERSION"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SDK_BUILD="$(xcrun --sdk macosx --show-sdk-build-version)"
set_string() { plutil -replace "$1" -string "$2" "$PLIST"; }
set_string DTXcode "$(printf '%02d%d%d' "$major" "${minor:-0}" "${patch:-0}")"
set_string DTXcodeBuild "$(xcodebuild -version | awk 'NR == 2 { print $3 }')"
set_string DTSDKName "macosx$SDK_VERSION"
set_string DTSDKBuild "$SDK_BUILD"
set_string DTPlatformName macosx
set_string DTPlatformVersion "$SDK_VERSION"
set_string DTPlatformBuild "$SDK_BUILD"
set_string DTCompiler com.apple.compilers.llvm.clang.1_0
set_string BuildMachineOSBuild "$(sw_vers -buildVersion)"
plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' "$PLIST"
if [[ -n "$WEBSITE_URL" ]]; then set_string StereoBridgeWebsite "$WEBSITE_URL"; fi

VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$PLIST")"
SUFFIX=""
if [[ "$MODE" == "--test" ]]; then SUFFIX="-test"; fi

sign_app() {
    local identity="$1" entitlements="$2"
    shift 2
    # Downloaded files, such as the profile, carry quarantine data that App
    # Store Connect rejects.
    xattr -cr "$APP"
    codesign --force --options runtime --entitlements "$entitlements" --sign "$identity" "$@" "$APP"
    codesign --verify --all-architectures --strict --verbose=2 "$APP"
}

if [[ "$CHANNEL" == "direct" ]]; then
    ZIP="$OUT/Stereo-Bridge-$VERSION$SUFFIX.zip"
    if [[ "$MODE" == "--test" ]]; then
        sign_app - "$ROOT/Packaging/Direct.entitlements"
    else
        sign_app "${SIGN_IDENTITY:-Developer ID Application}" "$ROOT/Packaging/Direct.entitlements" --timestamp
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
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    printf 'Created %s\n' "$ZIP"
    exit 0
fi

PKG="$OUT/Stereo-Bridge-$VERSION-app-store$SUFFIX.pkg"
ENTITLEMENTS="$STAGE/AppStore.entitlements"
cp "$ROOT/Packaging/AppStore.entitlements" "$ENTITLEMENTS"
rm -f "$PKG"
if [[ "$MODE" == "--test" ]]; then
    sign_app - "$ENTITLEMENTS"
    productbuild --component "$APP" /Applications "$PKG"
    printf 'Created %s\n' "$PKG"
    exit 0
fi

security cms -D -i "$PROVISIONING_PROFILE" -o "$STAGE/profile.plist"
buddy() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
APP_ID="$(buddy 'Print :Entitlements:com.apple.application-identifier' "$STAGE/profile.plist")"
TEAM_ID="$(buddy 'Print :TeamIdentifier:0' "$STAGE/profile.plist")"
[[ "$APP_ID" == *".$BUNDLE_ID" ]] || fail "The profile is for $APP_ID, not $BUNDLE_ID."
buddy "Add :com.apple.application-identifier string $APP_ID" "$ENTITLEMENTS"
buddy "Add :com.apple.developer.team-identifier string $TEAM_ID" "$ENTITLEMENTS"
install -m 644 "$PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"

sign_app "${SIGN_IDENTITY:-Apple Distribution}" "$ENTITLEMENTS" --timestamp
productbuild --component "$APP" /Applications \
    --sign "${INSTALLER_IDENTITY:-3rd Party Mac Developer Installer}" "$PKG"
pkgutil --check-signature "$PKG"
AUTH=(--api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID" --p8-file-path "$ASC_KEY_PATH")
xcrun altool --validate-app "$PKG" "${AUTH[@]}"
if [[ "$MODE" == "--upload" ]]; then
    xcrun altool --upload-package "$PKG" "${AUTH[@]}"
fi
printf 'Created %s\n' "$PKG"
