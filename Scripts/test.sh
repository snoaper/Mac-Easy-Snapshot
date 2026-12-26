#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
files=(Sources/*.swift)
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -warnings-as-errors "${(@)files:#Sources/App.swift}" Tests/*.swift -o .build/ShelfTests
.build/ShelfTests
