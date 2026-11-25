<p align="center"><img src="docs/assets/hero.png" alt="Vitro on iPhone and iPad" width="100%"></p>

# Vitro

Native iPhone and iPad client for the DeepSeek API. Built with SwiftUI and zero third-party Swift packages.

English · [简体中文](README_ZH.md)

> Unofficial client, not affiliated with DeepSeek. Bring your own API key.

## Features

- **Chat**: DeepThink reasoning, web search, images and documents, voice input and read-aloud
- **Branches**: Edit prompts, regenerate, switch versions, and configure models per chat
- **Reading**: Markdown, syntax highlighting, offline math formulas, and Mermaid diagrams
- **iPad**: Multi-window, adaptive sidebar, and keyboard shortcuts
- **System**: Share Extension, Widgets, Control Center, Shortcuts, and Spotlight
- **Data**: Local on-device storage, Keychain API key storage, and archive import/export

<p align="center"><img src="docs/assets/gallery.png" alt="Drawer search, dark reply, iPad multi-window, and settings" width="100%"></p>

## Getting Started

Requires Xcode 27 (tested on 27.2) and an iOS / iPadOS 18+ device or Simulator.

1. Clone the repository and open `DeepSeekChat.xcodeproj`
2. Select the `DeepSeekChat` scheme and run
3. Enter your [DeepSeek API Key](https://platform.deepseek.com/api_keys)

To run on a physical device, run `cp Config/Local.xcconfig.example Config/Local.xcconfig` and fill in your own Bundle ID, App Group, and Team ID.

## Privacy

No backend server. Messages, attachments, and audio are sent only to your configured API endpoint. When displaying web search sources, favicons are fetched directly from cited sites (or icon URLs returned by the API) without any third-party favicon proxy.

## Contributing & License

See [CONTRIBUTING](CONTRIBUTING.md) for development details. Licensed under [MIT](LICENSE), partially ported from [deepseek-ai/chat-demo](https://github.com/deepseek-ai/chat-demo); see [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES.md) for bundled assets.
