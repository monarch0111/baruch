import SwiftUI

public struct CallReportActions {
    var copyMarkdown, exportMarkdown, retry, delete: @MainActor () -> Void
    var rename: @MainActor (String) -> Void
    var fix: @MainActor (Problem) -> Void

    /// `retry` writes the notes after a failure, or when the call ended without them. `delete` should ask first.
    public init(copyMarkdown: @escaping @MainActor () -> Void, exportMarkdown: @escaping @MainActor () -> Void,
                retry: @escaping @MainActor () -> Void, delete: @escaping @MainActor () -> Void,
                rename: @escaping @MainActor (String) -> Void, fix: @escaping @MainActor (Problem) -> Void) {
        (self.copyMarkdown, self.exportMarkdown, self.retry) = (copyMarkdown, exportMarkdown, retry)
        (self.delete, self.rename, self.fix) = (delete, rename, fix)
    }
}

public struct CallReportView: View {
    public enum Tab: Sendable { case notes, transcript }

    let report: CallReport
    let actions: CallReportActions
    @State private var tab: Tab
    @State private var title: String
    @State private var isRenaming = false
    @FocusState private var editingTitle: Bool

    public init(_ report: CallReport, tab: Tab = .notes, actions: CallReportActions) {
        (self.report, self.actions) = (report, actions)
        self._tab = State(initialValue: tab)
        self._title = State(initialValue: report.title)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let problem = report.problem { ProblemBanner(problem, onFix: actions.fix) }
                PillTabs(title: "Show", options: [("Notes", .notes), ("Transcript", .transcript)], selection: $tab)
                if tab == .notes { notes } else { transcript }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 24).padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.window)
        .tint(Theme.accent)
    }

    private var header: some View {
        // Side by side when there is room, stacked in a narrow window.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                titleAndDate
                Spacer(minLength: 0)
                buttons
            }
            .frame(minWidth: 480)
            VStack(alignment: .leading, spacing: 12) {
                titleAndDate
                buttons
            }
        }
    }

    private var titleAndDate: some View {
        VStack(alignment: .leading, spacing: 4) {
            // A field only while renaming: macOS would put the cursor in it whenever the window opens.
            Group {
                if isRenaming {
                    TextField("Title", text: $title, axis: .vertical)
                        .textFieldStyle(.plain)
                        .focused($editingTitle)
                        .onAppear { editingTitle = true }
                        .onSubmit { editingTitle = false }
                        .onExitCommand { title = report.title; editingTitle = false }
                        .onChange(of: editingTitle) {
                            guard !editingTitle else { return }
                            saveTitle()
                            isRenaming = false
                        }
                } else {
                    Button { isRenaming = true } label: { Text(title).multilineTextAlignment(.leading).contentShape(.rect) }
                        .buttonStyle(.plain).focusable(false)
                        .accessibilityHint("Renames the call")
                }
            }
            .font(.system(size: 18, weight: .semibold)).tracking(-0.4)
            .foregroundStyle(Theme.text)
            .directed(by: title)
            .onDisappear(perform: saveTitle)
            .help("Click to rename")
            .accessibilityLabel("Call title")
            Text("\(report.date.formatted(date: .abbreviated, time: .shortened)) · \(durationText(report.duration)) · \(report.appName)")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            CopyButton(title: "Copy", action: actions.copyMarkdown)
                .help("Copy as Markdown (⇧⌘C)").keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Export…", systemImage: "square.and.arrow.up", action: actions.exportMarkdown)
                .help("Save as a Markdown file (⌘E)").keyboardShortcut("e")
            Button("Delete…", systemImage: "trash", action: actions.delete).buttonStyle(IconButtonStyle()).help("Delete this call")
        }
        .buttonStyle(PillButtonStyle())
        .fixedSize()
        .disabled(report.state == .writing)
    }

    private func saveTitle() {
        let new = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = new.isEmpty ? report.title : new
        if title != report.title { actions.rename(title) }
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
            draft
        case .failed(let problem):
            VStack(alignment: .leading, spacing: 10) {
                ProblemBanner(afterCall: problem, onFix: actions.fix)
                writeNow("The transcript is saved.")
            }
            draft
        case .notWritten:
            writeNow("This call ended before its final notes were written.").padding(16).card()
            draft
        case .ready:
            section("Summary") { summary(report.summary.isEmpty ? "There wasn't enough said to summarize." : report.summary) }
            section("Action items", count: report.actionItems.count) {
                if report.actionItems.isEmpty {
                    none("Nobody took on a task in this call.")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(report.actionItems.enumerated()), id: \.element.id) { index, item in
                            ActionItemRow(item: item).padding(.top, index == 0 ? 0 : 14)
                        }
                    }
                    .environment(\.blockLanguage, CallTextDirection.language(of: report.actionItems.map(\.task)))
                }
            }
            section("Decisions", count: report.decisions.count) {
                if report.decisions.isEmpty { none("Nothing was decided.") } else { BulletList(items: report.decisions, size: 13) }
            }
        }
    }

    private func writeNow(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.body)
            Spacer()
            Button("Write the notes now", action: actions.retry).buttonStyle(PillButtonStyle(kind: .primary))
        }
    }

    /// The last notes from during the call, while there are no final ones.
    @ViewBuilder private var draft: some View {
        if !report.summary.isEmpty { section("Summary from during the call") { summary(report.summary) } }
        if !report.decisions.isEmpty { section("Decisions", count: report.decisions.count) { BulletList(items: report.decisions, size: 13) } }
    }

    private func summary(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13)).foregroundStyle(Theme.text).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .directed(by: text)
    }

    private func section(_ title: String, count: Int = 0, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(title)
                if count > 0 { Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func none(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted)
    }

    @ViewBuilder private var transcript: some View {
        if report.transcript.isEmpty {
            none("Nothing was said.").padding(.vertical, 40).frame(maxWidth: .infinity)
        } else {
            TranscriptList(lines: report.transcript, size: 13)
        }
    }
}

private struct ActionItemRow: View {
    let item: ActionItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "circle").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.brandText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.task)
                    .font(.system(size: 13)).foregroundStyle(Theme.text).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if item.owner != nil || item.due != nil {
                    Text([item.owner, item.due].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
        }
        .directed(by: item.task)
        .accessibilityElement(children: .combine)
    }
}
