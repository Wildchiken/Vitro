import SwiftUI
import UIKit

extension EnvironmentValues {
    /// A term "Find in Conversation" jumped to; message text marks it for a few seconds.
    @Entry var findHighlight: String?
}

/// Marks the found term the way system find does, in each of the ways message text is drawn. The marked text
/// takes the main text color: a grey code comment would be unreadable on the mark in dark mode.
enum FindHighlight {
    private static let color = UIColor.systemYellow.withAlphaComponent(0.45)

    static func mark(_ term: String?, in string: NSMutableAttributedString) {
        guard let term else { return }
        for range in ConversationFind.ranges(of: term, in: string.string) {
            string.addAttributes([.backgroundColor: color, .foregroundColor: UIColor.label],
                                 range: NSRange(range, in: string.string))
        }
    }

    static func mark(_ term: String?, in attributed: inout AttributedString) {
        guard let term else { return }
        let text = String(attributed.characters)
        for range in ConversationFind.ranges(of: term, in: text) {
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            let length = text.distance(from: range.lowerBound, to: range.upperBound)
            let lower = attributed.characters.index(attributed.startIndex, offsetBy: start)
            let upper = attributed.characters.index(lower, offsetBy: length)
            attributed[lower..<upper].backgroundColor = Color(uiColor: color)
            attributed[lower..<upper].foregroundColor = Color(uiColor: .label)
        }
    }

    static func marked(_ term: String?, _ string: NSAttributedString) -> NSAttributedString {
        guard term != nil else { return string }
        let copy = NSMutableAttributedString(attributedString: string)
        mark(term, in: copy)
        return copy
    }
}
