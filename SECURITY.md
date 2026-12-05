# Security Policy

## Supported Versions

Only the latest release receives security fixes.

| Version | Supported |
| ------- | --------- |
| 1.1.x   | Yes       |

## Reporting a Vulnerability

Please do **not** open a public issue for security problems.

Report them privately through GitHub: open the repository's **Security** tab and choose **Report a vulnerability**. Include the app version, the iOS / iPadOS version, steps to reproduce, and the impact you expect.

You should get a first reply within 7 days. Once a fix ships, the advisory is published with credit to you, unless you would rather stay anonymous.

## Scope

In scope:

- How the API key is stored in the Keychain and sent to the configured endpoint
- Data leaving the device to anything other than the configured API endpoint
- Loading remote content such as images, favicons, and source links
- The offline KaTeX / Mermaid web renderer and its content security policy
- History archive import (malformed or hostile ZIP files)
- Deep links (`vitro://`), the Share Extension, and App Group data handoff

Out of scope: problems in the DeepSeek API or any third-party gateway you configure, and attacks that need an unlocked, jailbroken device.

## Handling Your Own API Key

Never paste a real API key into an issue, pull request, log, or screenshot. If you exposed one by accident, revoke it in your provider's console right away.
