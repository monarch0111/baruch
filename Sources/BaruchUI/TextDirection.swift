import SwiftUI

extension EnvironmentValues {
    /// Language of the surrounding block, if known: the line's own, or the one most of a list is in.
    @Entry var blockLanguage: SpokenLanguage?
}

/// How to lay out words from the call, decided per piece of text because a call can switch language at any moment.
/// The app's own labels go the way of the interface, and so does text with no words to go by.
///
/// Hebrew speech is full of English names, so "first strong letter wins" gets lines like "Postgres זה בסדר" backwards.
/// Text counts as Hebrew when more than a third of its words are, or any are and the block is Hebrew.
struct CallTextDirection: Equatable {
    var layout = LayoutDirection.leftToRight
    /// False for an English-only line in a Hebrew block: it starts at the right but keeps its full stop on the right too.
    var followsLayout = true

    init(_ text: String, in block: SpokenLanguage? = nil, interface: LayoutDirection = .leftToRight) {
        let (hebrew, total) = Self.count(text)
        guard total > 0 else {
            layout = block == .hebrew && !text.isEmpty ? .rightToLeft : interface
            // Or "2.1%" would read "%2.1".
            followsLayout = layout == .leftToRight || text.isEmpty
            return
        }
        layout = block == .hebrew || hebrew * 3 > total ? .rightToLeft : .leftToRight
        followsLayout = layout == .leftToRight || hebrew > 0
    }

    /// The language most of a list is in, so one English item in a Hebrew list doesn't jump to the other side.
    static func language(of texts: [String]) -> SpokenLanguage? {
        CallTextDirection(texts.joined(separator: " ")).layout == .rightToLeft ? .hebrew : nil
    }

    private static func count(_ text: String) -> (hebrew: Int, total: Int) {
        var hebrew = 0, total = 0
        for word in text.split(whereSeparator: \.isWhitespace) {
            guard let letter = word.unicodeScalars.first(where: \.properties.isAlphabetic) else { continue }
            total += 1
            if (0x0590...0x05FF).contains(letter.value) || (0xFB1D...0xFB4F).contains(letter.value) { hebrew += 1 }
        }
        return (hebrew, total)
    }
}

private struct Directed: ViewModifier {
    @Environment(\.blockLanguage) private var block
    @Environment(\.layoutDirection) private var interface
    let text: String

    func body(content: Content) -> some View {
        let direction = CallTextDirection(text, in: block, interface: interface)
        content
            .multilineTextAlignment(.leading)
            .writingDirection(strategy: direction.followsLayout ? .layoutBased : .contentBased)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, direction.layout)
    }
}

extension View {
    /// Lays the view out in the direction of `text`, filling the width so right-to-left text starts at the right edge.
    func directed(by text: String) -> some View { modifier(Directed(text: text)) }
}
