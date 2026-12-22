import SwiftUI

/// In place of a call while several are selected in the list: how many, and what can be done with all of them.
public struct SelectedCallsView: View {
    let count: Int
    let problem: Problem?
    let delete: @MainActor () -> Void

    /// `delete` should ask first. `problem` is why some of them are still here.
    public init(count: Int, problem: Problem? = nil, delete: @escaping @MainActor () -> Void) {
        (self.count, self.problem, self.delete) = (count, problem, delete)
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.brandText)
                .accessibilityHidden(true)
            Text("\(count) calls selected").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Button("Delete…", systemImage: "trash", role: .destructive, action: delete).buttonStyle(PillButtonStyle(large: true))
            if let problem { ProblemBanner(problem, onFix: { _ in }).frame(maxWidth: 440) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.window)
    }
}
