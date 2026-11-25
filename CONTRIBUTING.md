# Contributing to Vitro

Thank you for your interest in contributing to **Vitro**! Please review these project conventions before submitting a pull request.

## Local Signing Configuration

Vitro uses `Config/Base.xcconfig` with sensible defaults (`org.vitrochat.app`) for unsigned Simulator builds and CI.

To sign and run on a physical iPhone or iPad without polluting tracked files:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig` (gitignored) with your own reverse-DNS bundle identifier, App Group ID, and Apple Developer Team ID.

Developed and tested with Xcode 27.2.

## Architecture Principles

1. **Zero Third-Party Swift / SPM Dependencies**: All networking, SSE parsing, Markdown AST/highlighting, ZIP32 archiving, and UI components are implemented in pure Swift and Apple system frameworks. Offline formula and diagram assets (`KaTeX` 0.16.22 and `Mermaid` 11.10.1, both MIT-licensed) live under `DeepSeekChat/Resources/WebRender/`.
2. **Keep `Core/**` UIKit-Free**: Model, networking, persistence, localization, Markdown parser, and ZIP history modules listed in `scripts/test.sh` compile natively on macOS (`arm64-apple-macosx14.0`) for fast headless unit testing—do not import `UIKit` or `SwiftUI` in those files.
3. **Bilingual Copy**: Add every user-facing string to both Chinese (`zh-Hans`) and English dictionaries in `DeepSeekChat/Core/L10n/`, as well as `.strings` files for App Intents and extensions where applicable.
4. **Sequential CLI Checks**: Scripts share `build/ModuleCache`—run them sequentially rather than in parallel:

```sh
./scripts/typecheck.sh
./scripts/test.sh
./scripts/build.sh
./scripts/uitest.sh
```
