<p align="center"><img src="docs/assets/hero.png" alt="Vitro on iPhone: a chat with math, code and a table, and the long image preview" width="100%"></p>

# Vitro

A native AI chat app for iPhone and iPad that works with the DeepSeek API and compatible services. Built with SwiftUI and zero third-party Swift packages.

Requires iOS / iPadOS 18 or later. There is no App Store build: build it from source with Xcode, see [Getting Started](#getting-started).

English · [简体中文](README_ZH.md)

> Unofficial client. Not affiliated with, endorsed by, or sponsored by DeepSeek; "DeepSeek" is used here only to describe API compatibility. Bring your own API key.

## Features

- **Chat**: DeepThink reasoning, web search, images and documents, voice input and read-aloud
- **Branches**: Edit prompts, regenerate, switch versions, and configure models per chat
- **Reading**: Markdown, syntax highlighting, offline math formulas, and Mermaid diagrams, plus find-in-conversation
- **Share**: Pick messages and turn them into one long image with a preview, or quote and share a single message
- **Services**: Multiple API profiles, a custom address for compatible gateways, and a one-tap model list refresh
- **iPad**: Multi-window, adaptive sidebar, and keyboard shortcuts
- **System**: Share Extension, Widgets, Control Center, Shortcuts, and Spotlight
- **Data**: Local on-device storage, Keychain API key storage, and archive import/export

<p align="center"><img src="docs/assets/gallery.png" alt="Picking messages for a long image, dark mode with math and code, setting up an API key, DeepThink reasoning, and the chat list beside a conversation on iPad" width="100%"></p>

## Getting Started

Requires Xcode 27 (tested on 27.2) and an iOS / iPadOS 18+ device or Simulator.

1. Clone the repository and open `DeepSeekChat.xcodeproj`
2. Select the `DeepSeekChat` scheme and run
3. Enter your [DeepSeek API Key](https://platform.deepseek.com/api_keys)

To run on a physical device, run `cp Config/Local.xcconfig.example Config/Local.xcconfig` and fill in your own Bundle ID, App Group, and Team ID.

## Privacy

No backend server and no developer-side data collection or analytics. Your API key is stored only in the on-device Keychain and sent only to your configured API endpoint. Conversations, attachments, audio, and—if you set a location in Settings—your selected region or city are sent only to your configured API endpoint (location is included in chat context even when web search is off, and omitted when unset). Source favicons load directly from each source website's own host without following cross-host redirects. Remote images in replies are not loaded automatically and are fetched over HTTPS from their URL only after you tap to load them. Replies are AI-generated and labeled as such in the app; please review them before relying on them.

## Contributing & License

See [CONTRIBUTING](CONTRIBUTING.md) for development details, [CHANGELOG](CHANGELOG.md) for release notes, and [SECURITY](SECURITY.md) to report a vulnerability. Licensed under [MIT](LICENSE), partially ported from [deepseek-ai/chat-demo](https://github.com/deepseek-ai/chat-demo); see [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES.md) for bundled assets.
