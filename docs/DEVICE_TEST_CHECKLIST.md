# Release Device Checklist

Run this on a real iPhone (and an iPad if you have one) before tagging a release. These are the paths the Simulator cannot cover; everything else is in `scripts/test.sh` and `scripts/uitest.sh`.

Use a real API key of your own on the device. Never paste it into an issue, a log or a screenshot.

## Camera and photos

- [ ] `+` → Camera: the system camera opens, a photo can be taken, "Use Photo" adds it to the composer, and there's no visible stall after the shutter.
- [ ] Send that photo: the upload finishes and the reply refers to the image.
- [ ] `+` → Photos: pick a HEIC photo straight from the camera roll. It shows up as `.jpg` in the composer.
- [ ] Pick a 48 MP photo (ProRAW or a full-resolution shot). It's added quickly and uploads in reasonable time (downscaled to 4096 px).

## Paste

- [ ] Copy a photo in the Photos app, then long-press the message field → Paste. The image is attached and no "Allow Paste" prompt appears.
- [ ] Copy text in Safari, then long-press → Paste. The text goes into the field.
- [ ] Copy a PDF in the Files app, then use `+` → Paste from Clipboard. The PDF is attached. Allowing the system prompt here is expected.

## Typing

- [ ] Chinese Pinyin: type a few words. Candidates stay intact while composing, and nothing jumps or duplicates when a candidate is chosen.
- [ ] Japanese or another IME you use: same check.
- [ ] Hardware keyboard (iPad Magic Keyboard or Bluetooth): Return sends, Shift-Return adds a new line, ⌘-Return sends.
- [ ] Voice input: hold the mic, speak, and check the transcript lands in the field without wiping text typed before it.

## Navigation and accessibility

- [ ] Tap New Chat from the list and from inside a chat: the keyboard comes up in both cases.
- [ ] Delete a chat by swiping, then tap Undo in the toast. It comes back (the toast stays about 8 seconds).
- [ ] VoiceOver: go through list → chat → composer → attachment thumbnail. Every control is announced with a name, and attachments read their file names.
- [ ] Rotate the iPhone to landscape in a chat. The composer and reply stay readable and nothing is clipped.

## iPad

- [ ] Drag an image from Photos (Split View) onto the composer card. It's attached.
- [ ] Open a second window and check that drafts stay separate per window.
- [ ] Camera in Split View: the camera either works or the system explains that it's unavailable. No crash.

## Before tagging

- [ ] `./scripts/test.sh`, `./scripts/typecheck.sh` and `./scripts/uitest.sh` all pass.
- [ ] The CHANGELOG entry for the release is complete.
