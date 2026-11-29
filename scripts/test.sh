#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
# Match the checked-in native deployment target; no Node dependencies are installed.
NODE="$HOME/.nvm/versions/node/v22.23.0/bin/node"
[[ -x "$NODE" ]] || NODE=node
"$NODE" --check Resources/app.js
mkdir -p build
xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ContextStore.m Tests/context_store.m -framework Foundation -o build/context-store-tests
build/context-store-tests
xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Tests/transport.m -framework Foundation -framework Security -o build/transport-tests
build/transport-tests --self-test
build/transport-tests --early-error > build/early-error.jsonl
"$NODE" Tests/renderer.cjs build/early-error.jsonl
python3 Tests/mock_validation.py

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/cursor_visibility.m Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Sources/AudioTranscriber.m -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework Security -framework Carbon -framework Vision -framework ScreenCaptureKit -framework Speech -framework AVFoundation -framework CoreMedia -o build/cursor-visibility-tests
build/cursor-visibility-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/auto_capture.m Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Sources/AudioTranscriber.m -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework Security -framework Carbon -framework Vision -framework ScreenCaptureKit -framework Speech -framework AVFoundation -framework CoreMedia -o build/auto-capture-tests
build/auto-capture-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ChatGPTAuth.m Tests/chatgpt_auth.m -framework Foundation -framework Security -o build/chatgpt-auth-tests
build/chatgpt-auth-tests
xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ProviderClient.m Sources/ContextStore.m Tests/chatgpt_provider.m -framework Foundation -o build/chatgpt-provider-tests
build/chatgpt-provider-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/screen_access.m Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Sources/AudioTranscriber.m -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework Security -framework Carbon -framework Vision -framework ScreenCaptureKit -framework Speech -framework AVFoundation -framework CoreMedia -o build/screen-access-tests
build/screen-access-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ProviderClient.m Sources/ContextStore.m Tests/context_provider.m -framework Foundation -o build/context-provider-tests
build/context-provider-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/context_commands.m Sources/ProviderClient.m Sources/ContextStore.m Sources/ChatGPTAuth.m Sources/AudioTranscriber.m -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework Security -framework Carbon -framework Vision -framework ScreenCaptureKit -framework Speech -framework AVFoundation -framework CoreMedia -o build/context-command-tests
build/context-command-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/context_adversarial.m Sources/ContextStore.m -framework Foundation -o build/context-adversarial-tests
build/context-adversarial-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Tests/context_hardening.m Sources/ContextStore.m -framework Foundation -o build/context-hardening-tests
build/context-hardening-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/ContextStore.m Tests/interview_context.m -framework Foundation -o build/interview-context-tests
build/interview-context-tests

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -arch arm64 -Wall -Wextra -Wno-unused-parameter Sources/AudioTranscriber.m Tests/audio_transcriber.m -framework Cocoa -framework Speech -framework AVFoundation -framework ScreenCaptureKit -framework CoreMedia -o build/audio-transcriber-tests
build/audio-transcriber-tests
python3 Tests/interview_export.py
