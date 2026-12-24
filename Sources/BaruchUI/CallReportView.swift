import SwiftUI

public struct CallReportActions {
    var copy, email, exportMarkdown, retry, delete: @MainActor () -> Void
    /// The notes as plain text, for the share menu.
    var shared: @MainActor () -> String
    /// Nil when the title isn't the user's to change.
    var rename: (@MainActor (String) -> Void)?
    var fix: @MainActor (Problem) -> Void

    // What only some hosts offer. Nil hides it.

    /// Copies what is on screen, in place of `copy`, which copies the notes.
    public var copyTab: (@MainActor (CallReportView.Tab) -> Void)?
    /// Answers a question about the call. Asking a failed one again is the way to retry it.
    public var ask: (@MainActor (String) -> Void)?
    /// Goes back and forth between the notes and their translation.
    public var translate: (@MainActor () -> Void)?
    /// Writes the notes anew over the ones there are.
    public var regenerate: (@MainActor () -> Void)?
    public var showInFinder, openFolder: (@MainActor () -> Void)?

    /// `retry` writes the notes after a failure, or when the call ended without them. `delete` should ask first.
    public init(copy: @escaping @MainActor () -> Void, email: @escaping @MainActor () -> Void,
                shared: @escaping @MainActor () -> String, exportMarkdown: @escaping @MainActor () -> Void,
                retry: @escaping @MainActor () -> Void, delete: @escaping @MainActor () -> Void,
                rename: (@MainActor (String) -> Void)?, fix: @escaping @MainActor (Problem) -> Void) {
        (self.copy, self.email, self.shared) = (copy, email, shared)
        (self.exportMarkdown, self.retry) = (exportMarkdown, retry)
        (self.delete, self.rename, self.fix) = (delete, rename, fix)
    }
}

public struct CallReportView: View {
    public enum Tab: Sendable { case notes, transcript, ask }

    let report: CallReport
    let actions: CallReportActions
    @State private var tab: Tab
    @State private var title: String
    @State private var isRenaming = false
    @FocusState private var editingTitle: Bool
    @State private var question = ""
    @FocusState private var asking: Bool

    public init(_ report: CallReport, tab: Tab = .notes, actions: CallReportActions) {
        (self.report, self.actions) = (report, actions)
        self._tab = State(initialValue: tab)
        self._title = State(initialValue: report.title)
    }

    public var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    if let problem = report.problem { ProblemBanner(problem, onFix: actions.fix) }
                    if report.state == .loading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    } else {
                        PillTabs(title: "Show", options: tabs, selection: $tab)
                        switch tab {
                        case .notes: notes
                        case .transcript: transcript
                        case .ask: questions
                        }
                    }
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .id(Self.page)
            }
            .onChange(of: report.questions) { if tab == .ask { scroll.scrollTo(Self.page, anchor: .bottom) } }
            .onChange(of: tab) { if tab == .ask, !report.questions.isEmpty { scroll.scrollTo(Self.page, anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if tab == .ask { askBar } }
        .background(Theme.window)
        .tint(Theme.accent)
        // The notes bring a title of their own.
        .onChange(of: report.title) { if !isRenaming { title = report.title } }
    }

    private static let page = "page"

    private var tabs: [(label: String, value: Tab)] {
        [(String(localized: "Notes"), .notes), (String(localized: "Transcript"), .transcript)]
            + (actions.ask != nil && !report.transcript.isEmpty ? [(String(localized: "Ask"), .ask)] : [])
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
                } else if actions.rename == nil {
                    Text(title).textSelection(.enabled).accessibilityAddTraits(.isHeader)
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
            .modifier(Renamable(isOn: actions.rename != nil))
            Text(verbatim: callFacts(report.date.formatted(date: .abbreviated, time: .shortened), report.duration, report.appName))
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }

    private var isWriting: Bool { report.state == .writing }
    /// Whether there are notes to send. A host's can be missing, and then what is done with them is hidden.
    private var hasNotes: Bool { report.markdown.map { !$0.isEmpty && !isWriting } ?? true }
    private var canCopy: Bool {
        guard actions.copyTab != nil else { return true }
        return switch tab {
        case .notes: hasNotes
        case .transcript: !report.transcript.isEmpty
        case .ask: report.questions.contains { $0.state == .done }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Group { sending }.disabled(isWriting && report.markdown == nil)
            if report.state != .loading {
                Button("Delete…", systemImage: "trash", action: actions.delete).buttonStyle(IconButtonStyle()).help("Delete…")
            }
        }
        .buttonStyle(PillButtonStyle())
        .fixedSize()
    }

    @ViewBuilder private var sending: some View {
        if hasNotes {
            Button("Email", systemImage: "envelope", action: actions.email)
                .help("Start an email with the notes. Nothing is sent until you send it.")
        }
        if canCopy {
            CopyButton(title: "Copy") { if let copyTab = actions.copyTab { copyTab(tab) } else { actions.copy() } }
                .help(tab == .notes || actions.copyTab == nil ? "Copy the notes, to paste in an email or document (⇧⌘C)" : "Copy (⇧⌘C)")
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        if hasNotes {
            ShareLink(item: actions.shared(), subject: Text(report.title), preview: SharePreview(report.title)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(IconButtonStyle()).help("Send the notes to Messages, Notes, AirDrop and more")
        }
        if report.state != .loading { more }
    }

    private var more: some View {
        Menu {
            if let regenerate = actions.regenerate, hasNotes, !report.transcript.isEmpty {
                Button("Write the notes again", action: regenerate)
                Divider()
            }
            if let showInFinder = actions.showInFinder { Button("Show in Finder", action: showInFinder) }
            if let openFolder = actions.openFolder { Button("Open the folder of all calls", action: openFolder) }
            Button("Save with Transcript as Markdown…", action: actions.exportMarkdown).keyboardShortcut("e")
            Divider()
            Button("Delete…", role: .destructive, action: actions.delete)
        } label: { Label("More", systemImage: "ellipsis") }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(IconButtonStyle()).fixedSize().help("More")
    }

    private func saveTitle() {
        let new = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = new.isEmpty ? report.title : new
        if title != report.title { actions.rename?(title) }
    }

    // MARK: Notes

    @ViewBuilder private var notes: some View {
        switch report.state {
        case .loading: EmptyView()
        case .writing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(report.progress ?? String(localized: "Writing up the call. The transcript is already saved.")).font(.system(size: 13)).foregroundStyle(Theme.body)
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
        case .ready where report.markdown != nil:
            draft
        case .ready:
            section("Summary") { summary(report.summary.isEmpty ? String(localized: "There wasn't enough said to summarize.") : report.summary) }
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
        if report.state != .loading, !report.lookups.isEmpty { lookedUp }
        if report.state != .loading, !report.files.isEmpty {
            section("Files for the call", count: report.files.count) {
                ForEach(Array(report.files.enumerated()), id: \.offset) { _, name in
                    Label { Text(verbatim: name).textSelection(.enabled) } icon: { Image(systemName: "doc.text").foregroundStyle(Theme.muted) }
                        .font(.system(size: 13)).foregroundStyle(Theme.body)
                }
                none("Only their names are kept.")
            }
        }
    }

    /// Apart from the notes, because nobody said it.
    private var lookedUp: some View {
        section("Looked up during the call", count: report.lookups.count) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(report.lookups) { lookup in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: lookup.query).font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).directed(by: lookup.query)
                        LookedUpFacts(facts: lookup.facts)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                none("\(Brand.current.name) found these. Nobody said them on the call, and they aren't in what you email, copy or share.")
            }
        }
    }

    private func writeNow(_ text: LocalizedStringKey) -> some View {
        HStack {
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.body)
            Spacer()
            Button("Write the notes now", action: actions.retry).buttonStyle(PillButtonStyle(kind: .primary))
        }
    }

    /// The last notes from during the call, while there are no final ones.
    @ViewBuilder private var draft: some View {
        if let markdown = report.markdown, !markdown.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                if let translation = report.translation, let translate = actions.translate, hasNotes { translator(translation, translate) }
                NotesMarkdownView(markdown)
            }
        }
        if !report.summary.isEmpty { section("Summary from during the call") { summary(report.summary) } }
        if !report.decisions.isEmpty { section("Decisions", count: report.decisions.count) { BulletList(items: report.decisions, size: 13) } }
    }

    private func translator(_ translation: CallReport.Translation, _ translate: @escaping @MainActor () -> Void) -> some View {
        HStack(spacing: 10) {
            if translation.isWriting {
                ProgressView().controlSize(.small)
                Text("Translating…").font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                let language = Locale.current.localizedString(forIdentifier: translation.languageCode) ?? translation.languageCode
                Button(translation.isShown ? String(localized: "Show the original") : String(localized: "Translate to \(language)"), systemImage: "translate", action: translate)
                    .buttonStyle(PillButtonStyle())
                if let failure = translation.failure {
                    Text(failure).font(.system(size: 12)).foregroundStyle(Theme.amberText).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minHeight: 28)
    }

    private func summary(_ text: String) -> some View {
        SummaryText(text: text)
    }

    private func section(_ title: LocalizedStringKey, count: Int = 0, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(title)
                if count > 0 { Text(count, format: .number).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func none(_ text: LocalizedStringKey) -> some View {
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

// MARK: Questions

private extension CallReportView {
    @ViewBuilder var questions: some View {
        if report.questions.isEmpty {
            none("Ask anything about this call: what was decided, who does what, what was said about a topic.")
        }
        ForEach(report.questions) { asked in
            VStack(alignment: .leading, spacing: 8) {
                Text(asked.question).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.brandText)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).directed(by: asked.question)
                if !asked.answer.isEmpty { NotesMarkdownView(asked.answer) }
                switch asked.state {
                case .done: EmptyView()
                case .writing: if asked.answer.isEmpty { ProgressView().controlSize(.small) }
                case .failed(let why):
                    Text(why).font(.system(size: 13)).foregroundStyle(Theme.amberText).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { actions.ask?(asked.question) }.buttonStyle(PillButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var askBar: some View {
        HStack(spacing: 8) {
            TextField("Ask about this call…", text: $question, axis: .vertical).lineLimit(1...4)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($asking)
                .onSubmit(send).onAppear { asking = true }
            Button("Ask", systemImage: "arrow.up", action: send).buttonStyle(IconButtonStyle(tint: Theme.brandText))
                .opacity(words.isEmpty ? 0 : 1).disabled(words.isEmpty)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
        .frame(minHeight: 40)
        .card(radius: 20)
        .frame(maxWidth: 680)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.window)
    }

    var words: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    func send() {
        guard !words.isEmpty else { return }
        actions.ask?(words)
        question = ""
        asking = true
    }
}

private struct Renamable: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        if isOn { content.help("Click to rename").accessibilityLabel("Call title") } else { content }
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
