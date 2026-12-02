# Changelog

All notable changes to Vitro are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- **Long images**: pick messages in a conversation and turn them into one shareable image. A preview shows it before sharing, with a signature block naming the model that answered (can be turned off). Replies are drawn as in the chat, with formulas, tables and highlighted code; wide content wraps or shrinks instead of being cut off. Citation numbers are left out, and Mermaid diagrams appear as their source.
- **Message menu**: long-press a message to quote it in a reply, share it, or start picking messages for an image.
- **Find in conversation**: search the open chat. The keyboard is ready right away, results are readable text with one entry per matching paragraph, code block, table or list, and tapping one scrolls to it with the match highlighted, sideways too in long code lines and wide tables.
- **Model list refresh**: fetch every model the current service offers with one tap (or pull to refresh). The list is kept per API profile across launches.
- **Quick prompts**: optional starter lines on the new chat screen, off by default, editable in Settings › General.

### Changed

- The conversation list is flat titles under date labels, and New Chat is a labelled button beside Settings.
- On a new chat the top bar shows the full model name as a switcher; the dimmed New Chat button is gone.
- Composer switches are outlined capsules and `+` is an outlined button.
- Toolbar buttons and menus use the text color; blue marks the main action, "on" states, links and the actions in Settings.
- Tables fit the screen and wrap their text. Only a table with too many columns for that scrolls sideways, fading at the cut-off edge.
- Tapping Send closes the keyboard. A hardware-keyboard Return still keeps it open for the next message.
- If the API key can't be saved to the Keychain, Vitro says so instead of showing it as saved.
- On first launch, “Verify and Start” is one large filled button along the bottom edge, in reach above the keyboard; it never greys out, and without a key it puts the cursor in the key field. “Later” is neutral, and “Get an API Key” comes right after the key field.
- The long-press menu leads with Copy for the selected text, then Create Long Image… and Copy Full Reply (Copy Message and Edit on your own messages), so the long image no longer hides behind the “>” arrow. Share, Quote, Read Aloud and Regenerate follow in groups. “Select for Image” became “Create Long Image…”, as in the title menu, and “Quote Reply” became “Quote”.

### Fixed

- On iOS 26, chats had a grey slab as a title bar in dark mode; going back with a swipe it grew to the height of the list’s large title, covered the content and could stay behind. The bar now draws nothing and content is cut off below it.
- Text and tables no longer show below the composer.
- “Back to bottom” appears again when the end of a reply is hidden under the composer.
- On short phones in landscape, the composer’s lower edge no longer sits under the keyboard.
- Long images shrink long code lines to fit and indent the ones that still wrap; the preview no longer shows content behind its title.
- Inline code has a smaller, lighter box, and the brand mark reads better in dark mode.
- Sharing into Vitro from another app crashed the share extension on Send, and the content only appeared the next time Vitro was opened. Send now opens Vitro with it.
- A reply with very deeply nested quotes or lists could crash the app.
- A code block of a few hundred lines showed as an empty grey box.
- New Chat from inside a chat brought up the keyboard and then dropped it a second later.
- After leaving a chat with the keyboard up, the next chat opened no longer brings it back.
- A reply cut off by a dropped connection says so and offers Retry; before, it looked finished. An empty reply says so too.
- A reply that finished with thinking only is no longer titled “Stopped”.
- An error that comes back as a web page or raw JSON (usually a wrong API address) shows a readable message, and “request too large” is in the app’s language.
- Search results in the conversation list show no code fences or bold marks, and tapping one in a very long reply opens its start rather than its middle.
- A streaming reply is split into the same blocks as the finished one, so loose numbered lists and display formulas no longer jump when it ends.
- Very long replies keep the app more responsive while they stream.
- Picking messages for a long image no longer leaves text-selection handles on the screen.
- Message text and tables no longer show through behind the chat title; they fade out below the bar.
- Text selection handles on messages are blue instead of black.
- The conversation search field stays visible at accessibility text sizes.
- Tapping a result in the conversation list's search scrolls to that message and the highlight fades. Before, the chat opened without scrolling and the highlight stayed.
- Notices no longer sit on the conversation text. Short-lived ones come down over the title bar; standing ones (notifications, a save that failed) sit below it with the conversation starting underneath. All notices, including the cards under a failed or interrupted reply, share one look.
- On iPhone, the list's New Chat and Settings buttons no longer show through the keyboard while searching, or cover the composer while a chat slides in.
- The model list's "updated" time is written in the app's language; the Chinese screen could read "now更新".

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
