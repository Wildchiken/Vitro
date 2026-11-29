# Contributing to Vitro

Thank you for your interest in contributing to **Vitro**. Please review these conventions before opening a pull request.

## Requirements & Local Signing

Developed and tested on **Xcode 27.2** targeting **iOS / iPadOS 18.0+**.

Simulator builds work out of the box using defaults in `Config/Base.xcconfig` (`io.github.wildchiken.vitro`). To sign and run on a physical iPhone or iPad without modifying tracked files:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig` (gitignored) with your own `APP_BUNDLE_ID`, `APP_GROUP_ID`, and `DEVELOPMENT_TEAM`.

## Architecture Principles

1. **Zero Third-Party Swift / SPM Packages**: Networking, SSE parsing, Markdown AST/highlighting, ZIP32 archiving, and UI components are implemented in Swift and Apple system frameworks. Portions of the protocol, storage, history archive, localization, and layout logic are ported from [`deepseek-ai/chat-demo`](https://github.com/deepseek-ai/chat-demo) (MIT). Offline web rendering assets (`KaTeX` 0.16.22, KaTeX Fonts under SIL OFL 1.1, and `Mermaid` 11.10.1 with bundled dependencies) live under `DeepSeekChat/Resources/WebRender/`; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
2. **Keep `Core/**` UIKit-Free**: Model, networking, persistence, localization, Markdown parser, and ZIP history modules listed in `scripts/test.sh` compile natively on macOS (`arm64-apple-macosx14.0`) for fast headless unit testing—do not import `UIKit` or `SwiftUI` in those files.
3. **Bilingual Copy**: Add every user-facing string to both Chinese (`zh-Hans`) and English dictionaries in `DeepSeekChat/Core/L10n/`, as well as `.strings` files for App Intents and extensions where applicable.

## CLI Verification

Scripts share `build/ModuleCache` and should be executed sequentially:

```sh
# Fast full Swift type-check across the main target
./scripts/typecheck.sh

# Headless macOS pure-Swift unit test suite (36 suites)
./scripts/test.sh

# Full unsigned iOS Simulator build (app + Share Extension + Widgets Extension)
./scripts/build.sh

# Ephemeral Simulator XCUITest suite (auto-selects newest installed iOS runtime)
./scripts/uitest.sh
```

`.github/workflows/ci.yml` configures `test.sh`, `typecheck.sh`, and `build.sh` for pushes and PRs. It requires a runner image with Xcode 27.x and has not yet been validated on GitHub-hosted runners.

`uitest.sh` is not part of CI: it takes about 15 minutes and creates its own iPhone and iPad Simulators. Run it locally before opening a PR that touches `UI/`, and run nothing else in parallel, because a busy machine can make the test runner time out while it starts ("Timed out waiting for AX loaded notification"). If that happens, rerun it.

## Code Style

The repository ships a [`.swift-format`](.swift-format) configuration for the `swift-format` tool bundled with Xcode (4-space indentation, 140-column lines). Format the files you change:

```sh
xcrun swift-format format -i path/to/File.swift
xcrun swift-format lint path/to/File.swift
```

Existing files have not been reformatted in bulk yet, so please keep formatting-only changes to untouched code out of feature PRs. `scripts/typecheck.sh` should stay free of compiler warnings.

## Releases & Security

Record user-visible changes under **Unreleased** in [CHANGELOG.md](CHANGELOG.md). Before tagging a release, go through [docs/DEVICE_TEST_CHECKLIST.md](docs/DEVICE_TEST_CHECKLIST.md) on a real device: camera, input methods, hardware keyboards and real paste prompts can't be tested in the Simulator. Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md), not in public issues.

## Project Structure

```text
Config/
  Base.xcconfig               Default bundle ID, App Group & display name (`Vitro`)
  Local.xcconfig.example      Template for local developer signing overrides (gitignored)
  Info.plist                  Main app URL schemes (`vitro://`), App Group & user activity config
  *.entitlements              Parameterized App Group entitlements (`$(APP_GROUP_ID)`)
DeepSeekChat/
  App/                        App entry point, keyboard commands & scene routing (`DeepSeekChatApp`)
  Core/                       UIKit-free domain layer (compiled natively by macOS unit tests)
    API/                      Protocol models, streaming SSE decoder, HTTP/Files/ASR/TTS client
    Chat/                     Message tree, branching logic, FTS5 search index, atomic storage
    DI/                       Protocols, `DeepLink` parser, `WindowRouting`, `SharedHandoffStore`
    L10n/                     Modular bilingual (`zh-Hans` / `en`) localization tables
    Settings/                 Multi-profile `AppSettings` & Keychain persistence
  Features/
    History/                  Pure-Swift ZIP32 + CRC-32 archive importer/exporter (v3 format)
    Location/                 City & country catalog for localized web search
    Markdown/                 Incremental AST parser, syntax highlighter, offline KaTeX/Mermaid renderer
    Speech/                   `AVAudioEngine` capture/spectrum & 24 kHz PCM audio player
    SystemIntegration/        App Intents, Control Center intents, CoreSpotlight & background continuation
  UI/                         Root split view (a stack on iPhone), chat timeline, composer, onboarding, two-level Settings
  Resources/
    Assets.xcassets/          AppIcon (`Light` / `Dark` / `Tinted`) & semantic colors
    WebRender/                Bundled offline `KaTeX` 0.16.22, KaTeX Fonts & `Mermaid` 11.10.1 assets
DeepSeekShareExtension/       iOS Share Sheet extension with App Group file & text handoff
DeepSeekWidgetsExtension/     Home/Lock Screen widgets & iOS 18 Control Center controls
Tests/                        Headless 36-suite pure-Swift test runner
DeepSeekChatUITests/          iPhone & iPad XCUITest regression suite
```

## Migrating from an Earlier Bundle ID

Because the open-source release uses a new default Bundle ID (`io.github.wildchiken.vitro`), installing it creates a separate app container and does not automatically migrate data from earlier private builds.

1. In your previous install, open **Settings → Data & Privacy → Export History** to export a `.zip` archive.
2. In the new Vitro build, import that `.zip` archive from **Settings → Data & Privacy → Import History**.
3. Re-enter your API Key in **Settings → Account & API** (Keychain items do not carry over across bundle identifiers).
