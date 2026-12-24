import SwiftUI

/// Facts with where each was read, during a call and after it. Plain text: the words may be a stranger's.
struct LookedUpFacts: View {
    let facts: [LookedUp.Fact]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: fact.text).font(.system(size: 13)).foregroundStyle(Theme.text).lineSpacing(2)
                    Text(verbatim: fact.source).font(.system(size: 11)).foregroundStyle(Theme.muted)
                        .accessibilityLabel(String(localized: "Source: \(fact.source)"))
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .directed(by: fact.text)
                .accessibilityElement(children: .combine)
            }
        }
        .environment(\.blockLanguage, CallTextDirection.language(of: facts.map(\.text)))
    }
}
