#!/bin/zsh
# Build only on explicit invocation; no Swift/modules, TCC prompts, or network calls.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
xcrun clang -fobjc-arc -fno-modules -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra Tests/CaptureVerifier.m -framework Cocoa -framework ScreenCaptureKit -framework ImageIO -framework VideoToolbox -framework CoreMedia -framework CoreVideo -o build/capture-verifier
exec build/capture-verifier "$@"
