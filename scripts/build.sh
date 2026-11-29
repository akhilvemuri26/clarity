#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
# Build and verify a candidate before replacing the previous local build.
mkdir -p build
STAGE="$(mktemp -d "$PWD/build/.clarity-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Clarity.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/main.m Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Sources/AudioTranscriber.m -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework Security -framework Carbon -framework Vision -framework ScreenCaptureKit -framework Speech -framework AVFoundation -framework CoreMedia -o "$APP/Contents/MacOS/Clarity"
cp Resources/index.html Resources/app.js Resources/styles.css "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
./scripts/signing.py sign "$APP"
# Retain the last build until the verified candidate is in place.
if [[ -e build/Clarity.app ]]; then
 mv build/Clarity.app "$STAGE/previous.app"
fi
if ! mv "$APP" build/Clarity.app; then
 [[ ! -e "$STAGE/previous.app" ]] || mv "$STAGE/previous.app" build/Clarity.app
 exit 1
fi
echo "$PWD/build/Clarity.app"
