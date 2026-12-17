import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Runner

@main
struct DeepSeekChatTestRunner {
    static func main() async {
        do {
            try await MainActor.run {
                try testAPIConfigAndSettings()
            }
            print("[PASS] APIConfig + AppSettings + InMemoryKeychainStore")

            try testSSEDecoder()
            print("[PASS] SSEDecoder chunk-vs-byte equivalence (multi-byte UTF-8 + CRLF)")

            try testBranches()
            print("[PASS] Branches tree append + version switch")

            try testReplyLogicAndLayout()
            print("[PASS] ReplyLogic + ReplyLayoutBuilder")

            try testReplyAnswerMarkdown()
            print("[PASS] Exported replies show the answer only; a refused answer stays hidden")

            try testRelativeTimeFollowsInterfaceLanguage()
            print("[PASS] Relative times are written in the interface language")

            try testConversationFind()
            print("[PASS] Find in conversation: one hit per block, plain snippets, refused text hidden")

            try testReadAlong()
            try testTitleWriter()
            print("[PASS] Read-along: sentences, Markdown-proof matching, pause-calibrated timeline")

            try testBranchSwitchDirection()
            print("[PASS] Branch switch direction: forward, back, not a switch")

            try testCodeLines()
            print("[PASS] Code lines: split for line-by-line reveal")

            try await MainActor.run {
                try testStreamRedrawInterval()
            }
            print("[PASS] Long replies redraw less often while streaming")

            try await MainActor.run {
                try testMarkdownStreamingAndNestingLimits()
            }
            print("[PASS] Quote and list nesting is capped; streaming parses to the same blocks as the finished reply")

            let mdBench = try await MainActor.run {
                try testIncrementalMarkdownEngine()
            }
            let speedup = mdBench.fullMs / max(0.001, mdBench.incrementalMs)
            print(String(
                format: "[PASS] IncrementalMarkdownEngine (%d bytes, 80 chunks, %d frozen blocks): %.2fms vs %.2fms full (%.1fx faster)",
                mdBench.docBytes, mdBench.frozenCount, mdBench.incrementalMs, mdBench.fullMs, speedup
            ))

            let hlBench = try testMarkdownHighlighter()
            print(String(
                format: "[PASS] MarkdownHighlighter LRU cache: cold=%.2fms (6 renders), warm-120x=%.2fms",
                hlBench.coldMs, hlBench.warmMs
            ))

            try await testSessionRepository()
            print("[PASS] SessionRepository CRUD + file store + atomic replaceAll")

            try await testChatStoreStreamingAndCancellation()
            print("[PASS] ChatStore mock DI streaming (hot/cold isolation) + cancellation + export")

            try testHistoryArchiveRoundTrip()
            print("[PASS] HistoryArchive ZIP export -> import round-trip")

            try await testChatStoreSoftDeleteAndUndo()
            print("[PASS] ChatStore softDelete + undoDelete + delayed permanent commit")

            try await testPinnedSessionMigrationAndGrouping()
            print("[PASS] Pinned session migration + Repository/Store persistence & sort order")

            try await testChatStoreSerializedMutationsRollbackAndBackgroundFlush()
            print("[PASS] ChatStore serialized rename/pin rollback + flushAllForBackground")

            try await testSessionSearchIndexAndFullTextSearch()
            print("[PASS] SQLite FTS5 full-text search (CJK 1/2/3+ chars, snippets, branch reveal, replaceAll)")

            try await MainActor.run {
                try testAPIProfileMigrationIsolationAndSwitching()
            }
            print("[PASS] Multi-API profile migration, Keychain isolation & switching")

            try await testSystemPromptCompositionInStreamRequest()
            print("[PASS] Custom system prompt composition & stream request injection")

            try testDraftPersistenceRoundTripAndCleanup()
            print("[PASS] DraftPersistence atomic round-trip + blank trimming + empty cleanup")

            try await testSessionSystemPromptOverrideAndExportBuilder()
            print("[PASS] Per-session systemPrompt override + Markdown/PDF HTML export builder")

            try testDeepLinkParsing()
            print("[PASS] DeepLink URL scheme parsing (new/session/settings & validation)")

            try await testSessionRepositorySpotlightHooks()
            print("[PASS] SessionRepository -> SpotlightIndexing lifecycle hooks")

            try await testSoftDeleteDuringStreamingAndUndoPreservesContent()
            print("[PASS] Soft delete during streaming + undo preserves in-flight reply")

            try await testPerSessionModelThinkingSearchIsolationAndRetryOverride()
            print("[PASS] Per-session model/thinking/search isolation + retry override model")

            try await testLegacySessionSwitchesFallbackAndOverride()
            print("[PASS] Legacy session model/thinking/search fallback & explicit override")

            try testTypographyMetricsMathPlaceholderAndCitationPunctuation()
            print("[PASS] Math placeholder metrics sizing & citation punctuation spacing")

            try testTableColumnSizing()
            print("[PASS] Table column widths fill the screen, wrap long cells and fall back to scrolling")

            try await testBackgroundGenerationNotificationAndInterruptionContinue()
            print("[PASS] Background generation notifications, interruption flag & continue + preview backfill")

            try await testWindowRoutingPolicyNotificationPrimerAndPerWindowToast()
            print("[PASS] WindowRoutingPolicy single-window routing, per-window delete toast & notification primer")

            try await testSharedHandoffStoreAndAskDeepSeekRunner()
            print("[PASS] SharedHandoffStore package round-trip & AskDeepSeekRunner intent execution")

            try await testPerWindowNewChatDraftsExternalEntriesAndOnboarding()
            print("[PASS] Per-window new-chat draft isolation, non-overwriting external entries & foreground onboarding")

            try testShareHandoffPartialImportTransparentPNGAndCrashRecovery()
            print("[PASS] Share handoff partial batch (10 JPG + oversized + transparent PNG) & mid-import crash recovery")

            try await testShortcutsTimeoutAndColdStartNotificationRouting()
            print("[PASS] Shortcuts DeepThink timeout error mapping & cold-start single-window notification routing")

            try await testRemoteMarkdownImagePolicyLoaderAndPDFExport()
            print("[PASS] Remote Markdown image tap-to-load policy, URLProtocol zero-request guard & PDF export safety")

            try await testSameHostFaviconPolicyAndRedirectBlocking()
            print("[PASS] Same-host favicon policy, ephemeral session & blocked cross-host redirects")

            try testWebRenderCSPPolicy()
            print("[PASS] Offline Mermaid & KaTeX CSP + bundle allowlist policy")

            try testSearchSnippetsStripMarkdownAndChineseSummarySpacing()
            print("[PASS] Search snippet separators, word-boundary truncation & code/$5/__init__ fallback")

            try testMessageUsageSafetyTokensDecoding()
            print("[PASS] MessageUsage output_tokens_details.safety_tokens decoding + ReplyLogic propagation")

            try testModelLineupAndThinkingEffortEncoding()
            print("[PASS] Model lineup (flash / v4-pro), legacy id mapping & output_config.effort encoding")

            try await testImportedNamesStayInsideTheirFolder()
            print("[PASS] Imported names can't leave their folder")
            try testAPIRequestsAreNotCachedOrRedirectedElsewhere()
            print("[PASS] API requests: no disk cache, same-host redirects only, real model list required")
            try testPhotoLocationIsRemoved()
            print("[PASS] Photo location removed without re-encoding")
            try testClearedLocationIsNotReplayed()
            print("[PASS] A cleared location is not replayed")
            try testEarlierImagesAreLeftOutForTextOnlyModels()
            print("[PASS] Earlier images left out for text-only models")
            try await testTextAfterDisplayMathAndDictationAndPasteboard()
            print("[PASS] Text after display math, dictation spacing, copied web text")
            try testExportKeepsPinsAndConversationSettings()
            print("[PASS] Export keeps pins and conversation settings")
            try testKeysAndFilesStayWithTheirService()
            print("[PASS] Keys and file ids stay with their service")
            try await testSwitchingTypeAndSpeechModels()
            print("[PASS] Type switch and speech model names")
            try testProviderAddresses()
            print("[PASS] Provider addresses")
            try testClaudeRequestAndStream()
            print("[PASS] Claude request and stream translation")
            try testOpenAIRequestAndStream()
            print("[PASS] OpenAI-compatible request and stream translation")
            try await testVoiceCanUseItsOwnProfile()
            print("[PASS] Voice profile falls back safely")
            try await testUndoLastsAsLongAsItsButton()
            print("[PASS] Undo lasts as long as its button")

            print("ALL 55 TEST SUITES PASSED")
        } catch {
            fputs("TEST FAILURE: \(error)\n", stderr)
            exit(1)
        }
    }
}
