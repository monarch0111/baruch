import SwiftUI

public struct CallReportActions {
    var copyMarkdown, exportMarkdown, retry: @MainActor () -> Void
    var fix: @MainActor (Problem) -> Void

    /// `retry` writes the notes again after a failure.
    public init(copyMarkdown: @escaping @MainActor () -> Void, exportMarkdown: @escaping @MainActor () -> Void,
                retry: @escaping @MainActor () -> Void, fix: @escaping @MainActor (Problem) -> Void) {
        (self.copyMarkdown, self.exportMarkdown, self.retry, self.fix) = (copyMarkdown, exportMarkdown, retry, fix)
    }
}

public struct CallReportView: View {
    public enum Tab: Sendable { case notes, transcript }

    let report: CallReport
    let actions: CallReportActions
    @State private var tab: Tab

    public init(_ report: CallReport, tab: Tab = .notes, actions: CallReportActions) {
        (self.report, self.actions) = (report, actions)
        self._tab = State(initialValue: tab)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                PillTabs(title: "Show", options: [("Notes", .notes), ("Transcript", .transcript)], selection: $tab)
                if tab == .notes { notes } else { transcript }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.window)
        .tint(Theme.accent)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(report.title)
                    .font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                    .foregroundStyle(Theme.text)
                    .writingDirection(strategy: .contentBased)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text("\(report.date.formatted(date: .abbreviated, time: .shortened)) · \(durationText(report.duration)) · \(report.appName)")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Group {
                CopyButton(title: "Copy", action: actions.copyMarkdown)
                    .help("Copy as Markdown (⇧⌘C)").keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Export…", systemImage: "square.and.arrow.up", action: actions.exportMarkdown)
                    .help("Save as a Markdown file (⌘E)").keyboardShortcut("e")
            }
            .buttonStyle(PillButtonStyle())
            .fixedSize()
            .disabled(report.state == .writing)
        }
    }

    // MARK: Notes

    @ViewBuilder private var notes: some View {
        switch report.state {
        case .writing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Writing up the call. The transcript is already saved.").font(.system(size: 13)).foregroundStyle(Theme.body)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
        case .failed(let problem):
            VStack(alignment: .leading, spacing: 10) {
                ProblemBanner(afterCall: problem, onFix: actions.fix)
                HStack {
                    Text("The transcript is saved.").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Write the notes now", action: actions.retry).buttonStyle(PillButtonStyle(kind: .primary))
                }
            }
        case .ready:
            section("Summary") {
                Text(report.summary.isEmpty ? "There wasn't enough said to summarize." : report.summary)
                    .font(.system(size: 15)).foregroundStyle(Theme.text).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .directed(by: report.summary)
            }
            section("Action items", count: report.actionItems.count) {
                if report.actionItems.isEmpty {
                    none("Nobody took on a task in this call.")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(report.actionItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().overlay(Theme.border) }
                            ActionItemRow(item: item)
                        }
                    }
                    .environment(\.blockLanguage, CallTextDirection.language(of: report.actionItems.map(\.task)))
                }
            }
            section("Decisions", count: report.decisions.count) {
                if report.decisions.isEmpty { none("Nothing was decided.") } else { BulletList(items: report.decisions, size: 14) }
            }
        }
    }

    private func section(_ title: String, count: Int = 0, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(title)
                if count > 0 { Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func none(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted)
    }

    @ViewBuilder private var transcript: some View {
        if report.transcript.isEmpty {
            none("Nothing was said.").padding(.vertical, 40).frame(maxWidth: .infinity)
        } else {
            TranscriptList(lines: report.transcript, size: 14).padding(16).card()
        }
    }
}

private struct ActionItemRow: View {
    let item: ActionItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "circle").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.brandText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.task)
                    .font(.system(size: 14)).foregroundStyle(Theme.text).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if item.owner != nil || item.due != nil {
                    HStack(spacing: 6) {
                        if let owner = item.owner { Chip(text: owner, icon: "person.fill").accessibilityLabel("Owner: \(owner)") }
                        if let due = item.due { Chip(text: due, icon: "calendar").accessibilityLabel("Due: \(due)") }
                    }
                }
            }
        }
        .directed(by: item.task)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
