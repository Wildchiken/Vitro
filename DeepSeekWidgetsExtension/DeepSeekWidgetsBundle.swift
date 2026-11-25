import AppIntents
import SwiftUI
import WidgetKit

private enum WidgetDeepLinks {
    static let newChatURL = URL(string: "vitro://new")!
    static let voiceAskURL = URL(string: "vitro://new?voice=1")!
    static let brandAccent = Color(red: 0x4D / 255.0, green: 0x6B / 255.0, blue: 0xFE / 255.0)
}

@main
struct DeepSeekWidgetsBundle: WidgetBundle {
    var body: some Widget {
        DeepSeekQuickActionsWidget()
        NewChatControlWidget()
        VoiceAskControlWidget()
    }
}

// MARK: - Home Screen & Lock Screen Widget

struct QuickActionsEntry: TimelineEntry {
    let date: Date
}

struct QuickActionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickActionsEntry {
        QuickActionsEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickActionsEntry) -> Void) {
        completion(QuickActionsEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickActionsEntry>) -> Void) {
        completion(Timeline(entries: [QuickActionsEntry(date: Date())], policy: .never))
    }
}

struct DeepSeekQuickActionsWidget: Widget {
    static let kind = "org.vitrochat.app.quickActions"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: QuickActionsProvider()) { _ in
            DeepSeekQuickActionsView()
        }
        .configurationDisplayName("Vitro Quick Actions")
        .description("Start a new chat or ask Vitro with your voice.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct DeepSeekQuickActionsView: View {
    @Environment(\.widgetFamily) private var family

    private var isChinese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    }

    private var newChatTitle: String { isChinese ? "新对话" : "New Chat" }
    private var voiceAskTitle: String { isChinese ? "语音提问" : "Voice Ask" }

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        case .systemMedium:
            mediumView
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
            }
            .containerBackground(.clear, for: .widget)
            .widgetURL(WidgetDeepLinks.newChatURL)
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vitro")
                        .font(.headline)
                    Text(newChatTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .containerBackground(.clear, for: .widget)
            .widgetURL(WidgetDeepLinks.newChatURL)
        default:
            smallView
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(WidgetDeepLinks.brandAccent.opacity(0.16))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "sparkles")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(WidgetDeepLinks.brandAccent)
                    }
                Spacer()
                Image(systemName: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("Vitro")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(newChatTitle)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .padding(14)
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(WidgetDeepLinks.newChatURL)
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WidgetDeepLinks.brandAccent)
                Text("Vitro")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }

            HStack(spacing: 10) {
                Link(destination: WidgetDeepLinks.newChatURL) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.pencil")
                            .font(.body.weight(.semibold))
                        Text(newChatTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WidgetDeepLinks.brandAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Link(destination: WidgetDeepLinks.voiceAskURL) {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(WidgetDeepLinks.brandAccent)
                        Text(voiceAskTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(14)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

// MARK: - Control Center Widgets (iOS 18+)

struct OpenNewChatControlIntent: AppIntent {
    static var title: LocalizedStringResource = "New Chat"
    static var description = IntentDescription("Open Vitro in a new chat.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(WidgetDeepLinks.newChatURL))
    }
}

struct OpenVoiceAskControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Voice Ask"
    static var description = IntentDescription("Open Vitro and start voice dictation.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(WidgetDeepLinks.voiceAskURL))
    }
}

struct NewChatControlWidget: ControlWidget {
    static let kind = "org.vitrochat.app.control.newChat"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenNewChatControlIntent()) {
                Label("New Chat", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Chat")
        .description("Open Vitro in a new chat.")
    }
}

struct VoiceAskControlWidget: ControlWidget {
    static let kind = "org.vitrochat.app.control.voiceAsk"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenVoiceAskControlIntent()) {
                Label("Voice Ask", systemImage: "mic.fill")
            }
        }
        .displayName("Voice Ask")
        .description("Open Vitro and start voice dictation.")
    }
}
