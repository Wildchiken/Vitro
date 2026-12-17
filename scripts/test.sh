#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/ModuleCache

FILES=(
  DeepSeekChat/Core/API/*.swift
  DeepSeekChat/Core/DI/CoreProtocols.swift
  DeepSeekChat/Core/DI/DeepLink.swift
  DeepSeekChat/Core/DI/WindowRouting.swift
  DeepSeekChat/Core/DI/SharedHandoffStore.swift
  DeepSeekChat/Core/Settings/AppSettings.swift
  DeepSeekChat/Core/L10n/*.swift
  DeepSeekChat/Core/Chat/Models.swift
  DeepSeekChat/Core/Chat/Branches.swift
  DeepSeekChat/Core/Chat/ReplyLogic.swift
  DeepSeekChat/Core/Chat/ReplyLayout.swift
  DeepSeekChat/Core/Chat/ReplyNotice.swift
  DeepSeekChat/Core/Chat/UploadExtensions.swift
  DeepSeekChat/Core/Chat/DraftPersistence.swift
  DeepSeekChat/Core/Chat/SessionSearchIndex.swift
  DeepSeekChat/Core/Chat/ConversationFind.swift
  DeepSeekChat/Core/Chat/SessionRepository.swift
  DeepSeekChat/Core/Chat/ActiveStreamState.swift
  DeepSeekChat/Core/Chat/ChatStore*.swift
  DeepSeekChat/Features/Location/LocationCatalog.swift
  DeepSeekChat/Features/Location/LocationData.swift
  DeepSeekChat/Features/History/*.swift
  DeepSeekChat/Features/Markdown/MarkdownAST.swift
  DeepSeekChat/Features/Markdown/MarkdownBlockParser.swift
  DeepSeekChat/Features/Markdown/MarkdownInlineParser.swift
  DeepSeekChat/Features/Markdown/TypographyMetrics.swift
  DeepSeekChat/Features/Markdown/IncrementalMarkdownEngine.swift
  DeepSeekChat/Features/Markdown/MarkdownHighlighter.swift
  DeepSeekChat/Features/Speech/ReadAlong.swift
  DeepSeekChat/Core/Chat/TitleWriter.swift
  Tests/*.swift
)

xcrun swiftc -target arm64-apple-macosx14.0 -swift-version 5 -parse-as-library \
  -disable-sandbox -module-cache-path build/ModuleCache \
  -lsqlite3 \
  -o build/DeepSeekChatTests "${FILES[@]}"

./build/DeepSeekChatTests
