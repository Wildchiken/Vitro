<div align="center">
  <img src="docs/assets/hero.png" alt="Vitro Hero Showcase" width="100%" />

  <h1>Vitro</h1>
  <p>
    <strong>An independent, open-source native SwiftUI client for the DeepSeek API on iPhone &amp; iPad.</strong><br />
    Zero third-party Swift/SPM dependencies · Direct API protocol · Built for iOS 18+ &amp; iOS 26 Liquid Glass
  </p>

  <p>
    <strong>English</strong> | <a href="README_ZH.md">简体中文</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2018.0%2B-1A1815?style=flat-square" alt="Platform: iOS / iPadOS 18.0+" />
    <img src="https://img.shields.io/badge/Tested-Xcode%2027.2-4D6BFE?style=flat-square" alt="Tested with Xcode 27.2" />
    <img src="https://img.shields.io/badge/Dependencies-0%20Swift%20Packages-2B6B73?style=flat-square" alt="Zero Swift Dependencies" />
    <img src="https://img.shields.io/badge/License-MIT-4F483E?style=flat-square" alt="MIT License" />
  </p>
</div>

> [!NOTE]
> **Unofficial Third-Party Client**: Vitro is an independent, open-source client implementing the protocol of [`deepseek-ai/chat-demo`](https://github.com/deepseek-ai/chat-demo) for the DeepSeek API and Anthropic Messages-compatible endpoints. It is **not** affiliated with, sponsored by, or endorsed by DeepSeek.

---

## Highlights

- **Pure Native UI & iOS 26 Liquid Glass**: Minimum deployment target **iOS / iPadOS 18.0**. Automatically adopts iOS 26 Liquid Glass (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`) where available and gracefully falls back to system materials on iOS 18. Includes full Dynamic Type up to `AX3`, runtime Chinese/English switching, and a custom **Porcelain & DeepSeek Blue Glass (`#4D6BFE`)** app icon (`Light`, `Dark`, and `Tinted`).
- **Direct API Protocol (No Backend Proxy Required)**:
  - `POST /anthropic/v1/messages` streaming SSE client with DeepThink reasoning blocks, web search, interleaved thinking + search, `read_link` signature round-trips, auto-titling, auto-continuation on stop/token limit, and per-session model/prompt/mode isolation.
  - `POST /anthropic/v1/files` concurrent upload queue for images and documents (`rich_layout_recognition` / `user_data`) with automatic `file_id` re-upload recovery.
  - Multi-API profile management backed by isolated **Keychain** storage and custom base URL/proxy support.
  - `POST /v1/tools/asr` & `POST /v1/tools/tts` real-time voice input with `vDSP` spectrum visualization and `AVAudioPlayerNode` 24 kHz PCM streaming playback.
- **Branching Conversation Tree & Atomic Local Storage**:
  - Full `parentId` / `selectedChildId` message tree supporting prompt editing, regeneration, and inline version switching (`‹ 1 / 2 ›`).
  - Atomic file-backed persistence (`SessionRepository`) with per-session drafts, pinned chats, undoable soft-delete (even during active streaming), and an incremental **SQLite FTS5** full-text search index across CJK and Latin scripts.
- **Zero-Dependency Markdown + Offline KaTeX & Mermaid**:
  - Custom CommonMark/GFM block & inline parser with Incremental AST diffing, multi-language syntax highlighting, aligned tables, task lists, web citation badges (`[citation:N]`), and currency vs. LaTeX disambiguation.
  - Offscreen shared `WKWebView` rendering offline bundled **KaTeX 0.16.22** math formulas with baseline alignment and **Mermaid 11.10.1** diagrams with live diagram/source toggling.
- **Deep Apple Platform Integration**:
  - **iPadOS Multi-Window**: Independent per-window navigation, overlays, and routing (`WindowSessionController`), plus adaptive `NavigationSplitView` sidebar and iPhone full-canvas edge drawer.
  - **Extensions & System Triggers**: Share Extension (`DeepSeekShareExtension`), Home/Lock Screen Widgets & iOS 18 Control Center controls (`DeepSeekWidgetsExtension`), **Siri / Shortcuts** (`AppIntents`), **CoreSpotlight** indexing, and deep links (`vitro://`, plus backward-compatible `deepseekchat://`).
  - **Data Portability**: Lossless import/export of DeepSeek `export_format_version: 3` ZIP archives (pure-Swift STORE/DEFLATE + CRC-32) alongside Markdown (`.md`) and Editorial PDF (`.pdf`) exports.

---

## Visual Tour

<p align="center">
  <img src="docs/assets/screenshots_gallery.png" alt="Vitro iPhone Screenshots Showcase" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/icon_variants.png" alt="Vitro App Icon Light Dark Tinted" width="85%" />
</p>

---

## Quick Start

### Requirements

- **Xcode 27.2** (the version this project is developed and tested with). At least the iOS 26 SDK is required for the Liquid Glass APIs; older Xcode versions are untested.
- Runtime target: **iOS / iPadOS 18.0+**

### Build & Run

1. **Clone the repository**

   ```sh
   git clone https://github.com/<your-username>/<repo-name>.git
   cd <repo-name>
   ```

2. **(Optional for device signing) Create your local `.xcconfig`**

   Simulator builds and CI work out of the box with defaults in `Config/Base.xcconfig` (`org.vitrochat.app`). To sign and run on a physical iPhone or iPad, copy the untracked override template:

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```

   Set your own `APP_BUNDLE_ID`, `APP_GROUP_ID`, and `DEVELOPMENT_TEAM` inside `Config/Local.xcconfig` (gitignored).

3. **Open `DeepSeekChat.xcodeproj` & add your API Key**

   Select the `DeepSeekChat` scheme and run on Simulator or your device. On first launch (or in **Settings → Account & API**), enter your DeepSeek API Key (or a compatible proxy endpoint URL).

> [!IMPORTANT]
> **Upgrading from an Earlier / Private Build**: Because the default Bundle ID changed to `org.vitrochat.app`, installing this release creates a separate app container and will **not** migrate data automatically. Before removing your previous install, export your history as a ZIP archive (**Settings → Data & Privacy → Export History**), then import that ZIP archive in the new Vitro build and re-enter your API Key (Keychain entries do not transfer across different bundle identifiers).

---

## CLI Verification

All developer scripts share `build/ModuleCache` and should be executed sequentially:

```sh
# Fast full Swift type-check across the main target
./scripts/typecheck.sh

# Pure-Swift macOS unit test suite (30 suites: SSE, branching, FTS5, ZIP32, Markdown, routing, handoff)
./scripts/test.sh

# Full unsigned iOS Simulator build (app + Share Extension + Widgets Extension)
./scripts/build.sh

# Ephemeral Simulator XCUITests (iPhone + iPad multi-window, drawer, settings, onboarding, AX3)
./scripts/uitest.sh
```

A GitHub Actions workflow ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs `test.sh`, `typecheck.sh`, and `build.sh` on pushes and PRs. It needs a runner image that ships Xcode 27.x and has not been validated on GitHub-hosted runners yet.

---

## Project Structure

```text
Config/
  Base.xcconfig               Default bundle ID, App Group & display name (`Vitro`)
  Local.xcconfig.example      Template for local developer signing overrides (gitignored)
  Info.plist                  Main app URL schemes (`vitro://`), App Group & user activity config
  *.entitlements              Parameterized App Group entitlements (`$(APP_GROUP_ID)`)
DeepSeekChat/
  App/                        App entry point & scene routing (`DeepSeekChatApp`)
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
    SystemIntegration/        App Intents, CoreSpotlight indexing & background continuation
  UI/                         Root split/drawer shell, chat timeline, composer, onboarding, two-level Settings
  Resources/
    Assets.xcassets/          Porcelain & DeepSeek Blue Glass (`#4D6BFE`) AppIcon (`Light` / `Dark` / `Tinted`) & colors
    WebRender/                Bundled offline `KaTeX` 0.16.22 & `Mermaid` 11.10.1 assets
DeepSeekShareExtension/       iOS Share Sheet extension with App Group file & text handoff
DeepSeekWidgetsExtension/     Home/Lock Screen widgets & iOS 18 Control Center controls
Tests/                        Headless 30-suite pure-Swift test runner
DeepSeekChatUITests/          iPhone & iPad XCUITest regression suite
```

---

## License & Attributions

- **Vitro** is released under the [MIT License](LICENSE).
- Protocol design inspired by [`deepseek-ai/chat-demo`](https://github.com/deepseek-ai/chat-demo) (MIT License).
- Bundled offline rendering libraries under `DeepSeekChat/Resources/WebRender/`:
  - [`KaTeX`](DeepSeekChat/Resources/WebRender/KATEX_LICENSE.txt) (`0.16.22`, MIT License)
  - [`Mermaid`](DeepSeekChat/Resources/WebRender/MERMAID_LICENSE.txt) (`11.10.1`, MIT License)
