#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
DEST="${1:-$ROOT/dist/StereoBridgeVideo.driver}"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/stereo-bridge-driver.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

DRIVER="$STAGE/StereoBridgeVideo.driver"
mkdir -p "$DRIVER/Contents/MacOS"
install -m 644 "$ROOT/Driver/Info.plist" "$DRIVER/Contents/Info.plist"
clang -bundle -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 \
    -framework CoreAudio -framework CoreFoundation \
    -o "$DRIVER/Contents/MacOS/StereoBridgeVideo" \
    "$ROOT/Driver/StereoBridgeVideo.c"
codesign --force --sign - "$DRIVER"
codesign --verify --all-architectures --strict "$DRIVER"
ARCHS="$(lipo -archs "$DRIVER/Contents/MacOS/StereoBridgeVideo")"
if [[ "$ARCHS" != "arm64 x86_64" && "$ARCHS" != "x86_64 arm64" ]]; then
    printf 'Expected both arm64 and x86_64 driver slices; found %s\n' "$ARCHS" >&2
    exit 1
fi

mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
mv "$DRIVER" "$DEST"
printf 'Built %s\n' "$DEST"
