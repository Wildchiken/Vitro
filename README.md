<p align="center"><img src="docs/assets/hero.png" alt="Vitro, a native AI chat app for iPhone and iPad" width="100%"></p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-18%2B-black?logo=apple" alt="iOS and iPadOS 18 or later">
  <img src="https://img.shields.io/badge/UI-SwiftUI-0A84FF" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT license"></a>
</p>

<p align="center"><b>English</b> · <a href="README_ZH.md">简体中文</a> · <a href="#install">Install</a> · <a href="#build">Build</a> · <a href="#privacy">Privacy</a></p>

<p align="center"><sub>Unofficial, not affiliated with or endorsed by DeepSeek, Anthropic or OpenAI. Their names only describe API compatibility.</sub></p>

## Features

- **Chat**: DeepThink reasoning, web search, images and documents, voice, read-aloud
- **Reading**: Markdown, code highlighting, offline math, Mermaid, find in conversation
- **Organize**: branches, a model per chat, search, pinning
- **Share**: pick messages, get one long image
- **Native**: iPad multi-window, widgets, Control Center, Shortcuts, Spotlight, share extension
- **Yours**: your own key and address, several API profiles, history on the device, ZIP export
- **APIs**: DeepSeek, Claude, or any OpenAI-compatible service; voice can use its own profile

## Screenshots

<p align="center">
  <img src="docs/assets/shot-reasoning.png" width="24%" alt="Reasoning, then the answer">
  <img src="docs/assets/shot-share.png" width="24%" alt="Picking messages for a long image">
  <img src="docs/assets/shot-dark.png" width="24%" alt="Dark mode with math and code">
  <img src="docs/assets/shot-setup.png" width="24%" alt="Setting up your API key">
</p>
<p align="center"><img src="docs/assets/shot-ipad.png" width="97%" alt="iPad: the chat list beside a conversation"></p>

## Install

There is no App Store build. Download the `.ipa` from [Releases](https://github.com/Wildchiken/Vitro/releases/latest) and sideload it (Sideloadly, AltStore or similar), which signs it with your own Apple ID. With a free Apple ID it has to be refreshed every 7 days. Needs iOS / iPadOS 18 or later.

## Build

SwiftUI, no third-party Swift packages. Needs Xcode 27 (tested on 27.2).

```bash
git clone https://github.com/Wildchiken/Vitro.git
open Vitro/DeepSeekChat.xcodeproj
```

Run the `DeepSeekChat` scheme, then pick the API type and paste your key. Reasoning and web search work with DeepSeek and Claude; Claude has no speech. For a real device, first copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your Bundle ID, App Group and Team ID.

## Privacy

- No backend and no analytics. The developer collects nothing.
- Your key stays in the Keychain. Chats, attachments and audio go only to the API addresses you set.
- Remote images in replies load only when you tap them.

<details>
<summary>More detail</summary>

- A region or city set in Settings is sent with your chats to that address, even with web search off. Unset, nothing is sent.
- Source favicons load straight from each source's own host, without following cross-host redirects.
- Remote images are fetched over HTTPS.
- Replies are AI-generated and labeled so in the app. Check them before relying on them.

</details>

---

<p align="center"><sub><a href="CONTRIBUTING.md">Contributing</a> · <a href="CHANGELOG.md">Changelog</a> · <a href="SECURITY.md">Security</a> · <a href="LICENSE">MIT</a>, with parts ported from <a href="https://github.com/deepseek-ai/chat-demo">deepseek-ai/chat-demo</a> (<a href="THIRD_PARTY_NOTICES.md">notices</a>)</sub></p>
