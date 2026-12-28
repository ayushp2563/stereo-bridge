#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
PRODUCT="StereoBridge"
APP_NAME="Stereo Bridge.app"
DEST="$ROOT/dist/$APP_NAME"
PLIST="$ROOT/Packaging/Info.plist"

usage() {
    printf 'Usage: %s [--universal]\n' "${0##*/}"
}

BUILD_ARGS=(--package-path "$ROOT" -c release)
UNIVERSAL=false
if [[ $# -eq 1 && ( "$1" == "--help" || "$1" == "-h" ) ]]; then
    usage
    exit 0
elif [[ $# -eq 1 && "$1" == "--universal" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
    UNIVERSAL=true
elif [[ $# -ne 0 ]]; then
    usage >&2
    exit 2
fi

plutil -lint "$PLIST"
swift build "${BUILD_ARGS[@]}" --product "$PRODUCT"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
if [[ "$UNIVERSAL" == true ]]; then
    ARCHS="$(lipo -archs "$BIN_DIR/$PRODUCT")"
    if [[ "$ARCHS" != "arm64 x86_64" && "$ARCHS" != "x86_64 arm64" ]]; then
        printf 'Expected both arm64 and x86_64 executable slices; found %s\n' "$ARCHS" >&2
        exit 1
    fi
fi

mkdir -p "$ROOT/dist"
STAGE="$(mktemp -d "$ROOT/dist/.stereo-bridge.XXXXXX")"
APP="$STAGE/$APP_NAME"
PREVIOUS="$STAGE/previous.app"
cleanup() {
    if [[ -e "$PREVIOUS" && ! -e "$DEST" && ! -L "$DEST" ]]; then
        if ! mv "$PREVIOUS" "$DEST"; then
            printf 'Could not restore the previous bundle from %s\n' "$PREVIOUS" >&2
            return 1
        fi
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$STAGE/AppIcon.iconset"
install -m 755 "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"
install -m 644 "$PLIST" "$APP/Contents/Info.plist"
"$ROOT/scripts/build-driver.sh" "$APP/Contents/Resources/StereoBridgeVideo.driver"

sips -s format png "$ROOT/Packaging/AppIcon.svg" --out "$STAGE/AppIcon.png" >/dev/null
for size in 16 32 128 256 512; do
    doubled=$((size * 2))
    sips -z "$size" "$size" "$STAGE/AppIcon.png" \
        --out "$STAGE/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$doubled" "$doubled" "$STAGE/AppIcon.png" \
        --out "$STAGE/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$STAGE/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
codesign --verify --all-architectures --strict --verbose=2 "$APP"
test -x "$APP/Contents/MacOS/$PRODUCT"

# Keep any previous bundle intact until the replacement has been validated.
if [[ -L "$DEST" || ( -e "$DEST" && ! -d "$DEST" ) ]]; then
    printf 'Cannot replace %s: expected an app bundle directory\n' "$DEST" >&2
    exit 1
fi
if [[ -d "$DEST" ]]; then
    mv "$DEST" "$PREVIOUS"
fi
mv "$APP" "$DEST"
printf 'Built and verified %s\n' "$DEST"
