# Clarity

A native macOS assistant with a floating chat interface, screen context, background context packs, interview preparation, and audio transcription.

## Requirements

- Apple Silicon Mac running macOS 14 or later
- Xcode Command Line Tools (`xcode-select --install`)
- Python 3
- Node.js 22 for JavaScript checks and renderer tests (the test script prefers 22.23.0)

## Build and run

Provision a persistent local signing identity once on your Mac:

```sh
./scripts/signing.py provision
```

Build and install:

```sh
./scripts/install.sh
open "$HOME/Applications/Clarity.app"
```

To build without installing, run `./scripts/build.sh`. The app is written to `build/Clarity.app`.

## Configure

```sh
# Enter an OpenAI API key through a hidden prompt
./scripts/configure.sh key

# Or connect a ChatGPT account
./scripts/configure.sh connect-chatgpt
./scripts/configure.sh chatgpt-status
```

Screen capture, microphone, and speech recognition features require the corresponding macOS permissions. Enable them when using those features.

## Validate

```sh
./scripts/test.sh
```

The suite runs JavaScript checks and native tests sequentially. Additional focused signing tests are available in `scripts/test-signing-*.py`.

## Project layout

- `Sources/`: Objective-C application, provider, authentication, context, and audio code
- `Resources/`: embedded HTML, CSS, JavaScript, and app metadata
- `Tests/`: native, Python, and JavaScript tests
- `scripts/`: build, install, signing, configuration, and interview export utilities

Build output, local signing material, screenshots, research captures, and personal session evidence are excluded from version control. Provision signing independently on each development Mac; never commit signing keys or account credentials.
