#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="$PWD/.build/Mac Easy Snapshot.app"
version="$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")"
output="$PWD/.build/Mac-Easy-Snapshot-$version-macOS.zip"
codesign --verify --all-architectures --strict "$bundle"
lipo "$bundle/Contents/MacOS/MacEasySnapshot" -verify_arch arm64 x86_64
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
release="$stage/Mac Easy Snapshot"
mkdir -p "$release/Resources"
/usr/bin/ditto --noextattr --norsrc "$bundle" "$release/Mac Easy Snapshot.app"
cp Scripts/install.sh "$release/Install.command"
cp Scripts/install.sh "$release/Uninstall.command"
chmod 755 "$release/"*.command
cp README.md "$release/"
cp Resources/AppIcon.png "$release/Resources/"
codesign --verify --all-architectures --strict "$release/Mac Easy Snapshot.app"
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$release" "$output"
unzip -tq "$output"
(cd .build && shasum -a 256 "${output:t}" > "${output:t}.sha256")
echo "Packaged $output"
