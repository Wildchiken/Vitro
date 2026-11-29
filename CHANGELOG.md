# Changelog

All notable changes to Vitro are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-11-29

First public release. Vitro is an unofficial native iPhone and iPad client for DeepSeek-compatible APIs, built with SwiftUI and no third-party Swift packages.

### Added

- **Chat**: streaming replies, DeepThink reasoning with an adjustable thinking effort, web search with cited sources, image and document attachments, voice input, and read-aloud.
- **Composer**: paste images and files straight into the message field (long-press Paste or ⌘V), drag and drop on iPad, and a hardware-keyboard Return to send. New chats put the cursor in the field right away.
- **Attachments**: HEIC and TIFF images are converted to JPEG or PNG, images over 4096 px are downscaled before upload, and one unsupported or oversized file no longer blocks the rest of a batch: the valid files are added and the skipped ones are listed.
- **Branches**: edit a prompt or regenerate a reply, then switch between versions. Model and system prompt can be set per chat.
- **Reading**: Markdown, syntax-highlighted code blocks, offline KaTeX math, and Mermaid diagrams.
- **Navigation**: a system split view that becomes a stack on iPhone, with conversation search, pinning, swipe actions, and undo after delete.
- **iPad**: multiple windows, an adaptive sidebar, and keyboard shortcuts.
- **System integration**: Share Extension, Home and Lock Screen widgets, Control Center controls, Shortcuts, and Spotlight.
- **Accounts**: multiple API profiles, a custom base URL for compatible gateways, balance display, and a connection test.
- **Data**: on-device storage, API keys in the Keychain, and history import and export as ZIP archives.
- **Languages**: Simplified Chinese and English, plus light and dark appearance and support for the largest accessibility text sizes.
