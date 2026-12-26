#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build"
bundle="$out/Mac Easy Snapshot.app"
icons="$out/MacEasySnapshot.iconset"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$icons"
architectures=("$(uname -m)")
if [[ "${1:-}" == --universal ]]; then architectures=(arm64 x86_64); fi
binaries=()
for arch in "${architectures[@]}"; do
    binary="$out/MacEasySnapshot-$arch"
    xcrun swiftc -parse-as-library -swift-version 5 -target "$arch-apple-macosx14.0" \
        -Osize -whole-module-optimization -warnings-as-errors Sources/*.swift -o "$binary"
    binaries+=("$binary")
done
/usr/bin/lipo -create "${binaries[@]}" -output "$bundle/Contents/MacOS/MacEasySnapshot"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/swift Scripts/Icon.swift "$icons"
/usr/bin/iconutil --convert icns --output "$bundle/Contents/Resources/MacEasySnapshot.icns" "$icons"
/usr/bin/codesign --force --sign - --options runtime --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict --verbose=2 "$bundle"
/usr/bin/lipo -info "$bundle/Contents/MacOS/MacEasySnapshot"
echo "Built $bundle"
