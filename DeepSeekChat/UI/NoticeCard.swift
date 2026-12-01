import SwiftUI

/// How serious a notice is, shown by its icon alone.
enum NoticeIcon {
    case error, warning, success
    case symbol(String)

    var name: String {
        switch self {
        case .error: "exclamationmark.triangle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .success: "checkmark.circle.fill"
        case let .symbol(name): name
        }
    }

    var tint: Color {
        switch self {
        case .error: .errorText
        case .warning: .orange
        case .success: .successText
        case .symbol: .brandText
        }
    }
}

/// The one look for every notice: toasts, the strips under the title bar and the cards under a reply that
/// failed or stopped. A solid card, an icon, the message, then text buttons.
struct NoticeCard<Actions: View>: View {
    var icon: NoticeIcon?
    var text: String
    /// Full width. A short confirmation hugs its text instead.
    var stretches = true
    var fill = Color.elevatedFill
    /// Keeps the buttons beside a message that wraps, for a notice floating over a title bar, where a third
    /// line would reach the text below.
    var staysShort = false
    var dismissLabel = ""
    var onDismiss: (() -> Void)?
    @ViewBuilder var actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
        Group {
            if staysShort && !dynamicTypeSize.isAccessibilitySize {
                row(messagePadding: DSSpacing.xs)
            } else {
                // One row while the message fits on one line; otherwise the buttons move under it.
                ViewThatFits(in: .horizontal) {
                    row(messagePadding: DSSpacing.sm + 2)
                    stacked
                }
            }
        }
        .padding(.horizontal, DSSpacing.md)
        .frame(minHeight: 44)
        .background(fill, in: shape)
        .overlay(shape.strokeBorder(Color.hairline, lineWidth: 0.5))
    }

    private func row(messagePadding: CGFloat) -> some View {
        HStack(spacing: DSSpacing.sm) {
            message.padding(.vertical, messagePadding)
            if stretches { Spacer(minLength: 0) }
            buttons
            closeButton
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                message.padding(.vertical, DSSpacing.sm + 2)
                if stretches { Spacer(minLength: 0) }
                closeButton
            }
            // Tucked under the message: the buttons' tap area already leaves room around their titles. At
            // accessibility sizes the titles fill that area, so they need their own space.
            HStack(spacing: DSSpacing.md) { buttons }
                .padding(.leading, icon == nil ? 0 : iconWidth + DSSpacing.sm)
                .padding(.top, dynamicTypeSize.isAccessibilitySize ? 0 : -DSSpacing.md)
                .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? DSSpacing.sm : 0)
        }
    }

    private var message: some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
            if let icon {
                Image(systemName: icon.name)
                    .foregroundStyle(icon.tint)
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
            }
            Text(text)
                .foregroundStyle(Color.primaryText)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DSFont.rowTitle)
    }

    private var buttons: some View {
        Group { actions }
            .font(DSFont.rowTitle.weight(.semibold))
            .buttonStyle(NoticeButtonStyle())
    }

    @ViewBuilder
    private var closeButton: some View {
        if let onDismiss {
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.secondaryText)
                    .frame(width: 32, alignment: .trailing)
            }
            .buttonStyle(NoticeButtonStyle())
            .accessibilityLabel(dismissLabel)
        }
    }
}

private struct NoticeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.brandText : Color.tertiaryText)
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}
