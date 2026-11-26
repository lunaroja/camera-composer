#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="${CAMERA_BENCH_BUILD_DIR:-$root/build/internal}"
identity="${CAMERA_BENCH_SIGNING_IDENTITY:-}"

if [[ -z "$identity" ]]; then
    identities="$(security find-identity -v -p codesigning | awk '/"Apple Development: / {print $2}')"
    if [[ -z "$identities" || "$identities" == *$'\n'* ]]; then
        echo 'Set CAMERA_BENCH_SIGNING_IDENTITY to one local Apple Development identity.' >&2
        exit 1
    fi
    identity="$identities"
fi

xcodebuild -project "$root/MacWebcamController.xcodeproj" -scheme MacWebcamController \
    -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$build_dir" CODE_SIGNING_ALLOWED=NO -quiet build

app="$build_dir/Build/Products/Release/MacWebcamController.app"
codesign --force --sign "$identity" --options runtime --timestamp=none \
    --entitlements "$root/MacWebcamController/MacWebcamController.entitlements" "$app"
codesign --verify --strict --verbose=2 "$app"
printf '%s\n' "$app"
