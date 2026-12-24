import SwiftUI

/// What the live view can do. A nil action hides its control.
public struct LiveCallActions {
    var stop, answerNow, updateNotes: @MainActor () -> Void
    var answerAutomatically: @MainActor (Bool) -> Void
    var copy: @MainActor (String) -> Void
    var fix: @MainActor (Problem) -> Void
    var pause, resume: (@MainActor () -> Void)?
    var share: (@MainActor (ShareSource.ID?) -> Void)?
    var setLanguage: (@MainActor (LanguageSetting) -> Void)?
    var keepListening: @MainActor () -> Void
    public var files: FileActions?
    /// Looks up what was just said.
    public var lookUp: (@MainActor () -> Void)?
    /// Turn lookups, and those on the web, on or off.
    public var setLooksThingsUp, setSearchesWeb: (@MainActor (Bool) -> Void)?

    /// `share(nil)` means the user stopped presenting.
    public init(stop: @escaping @MainActor () -> Void, answerNow: @escaping @MainActor () -> Void, updateNotes: @escaping @MainActor () -> Void,
                answerAutomatically: @escaping @MainActor (Bool) -> Void, copy: @escaping @MainActor (String) -> Void,
                fix: @escaping @MainActor (Problem) -> Void,
                pause: (@MainActor () -> Void)? = nil, resume: (@MainActor () -> Void)? = nil,
                share: (@MainActor (ShareSource.ID?) -> Void)? = nil, setLanguage: (@MainActor (LanguageSetting) -> Void)? = nil,
                keepListening: @escaping @MainActor () -> Void = {}) {
        self.keepListening = keepListening
        (self.stop, self.answerNow, self.updateNotes, self.answerAutomatically) = (stop, answerNow, updateNotes, answerAutomatically)
        (self.copy, self.fix) = (copy, fix)
        (self.pause, self.resume, self.share, self.setLanguage) = (pause, resume, share, setLanguage)
    }
}

/// The call while it runs, with what to say now at the top: the answer while a question is open, then questions to ask.
/// Once answered, the answer folds to one line. The summary comes last. Everything else is in the menu or behind the last line heard. The answer is at the top and grows downwards, so its lines stay put while it is
/// written. Notes hold still while scrolled.
public struct LivePanelView: View {
    let call: LiveCall
    let levels: @MainActor () -> AudioLevels
    let actions: LiveCallActions
    @State private var tab: Tab
    /// The earlier answer being looked at; nil follows the latest.
    @State private var heldAnswer: SuggestedAnswer.ID?
    @State private var height: CGFloat = 740
    /// The answer shown as one line, because the user has replied.
    @State private var foldedAnswer: SuggestedAnswer.ID?
    /// Opened again by the user, so it stays open.
    @State private var openedAnswer: SuggestedAnswer.ID?
    /// The result the user put away. The next one shows again.
    @State private var hiddenLookup: LookedUp.ID?
    @State private var isPicking = false
    private let foldDelay: Double
    private struct FoldKey: Equatable { let id: UUID, isSpent: Bool }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public enum Tab: Sendable { case notes, transcript }

    /// `levels` is a closure because it changes many times a second: only the meters read it, so only they redraw.
    public init(_ call: LiveCall, levels: @escaping @MainActor () -> AudioLevels, tab: Tab = .notes, foldDelay: Double = 5, actions: LiveCallActions) {
        self.foldDelay = foldDelay
        (self.call, self.levels, self.actions) = (call, levels, actions)
        self._tab = State(initialValue: tab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 0) {
                answersSwitch
                if let reason = call.microphoneOnly { microphoneOnly(reason).padding(.horizontal, 16).padding(.bottom, 10) }
                ForEach(call.problems, id: \.self) {
                    ProblemBanner($0, compact: true, onFix: actions.fix).padding(.horizontal, 12).padding(.bottom, 10)
                }
                if let late = call.catchingUp { catchingUp(late).padding(.horizontal, 12).padding(.bottom, 10) }
                if let endsAt = call.endsAt { ending(at: endsAt).padding(.horizontal, 12).padding(.bottom, 10) }
                if let files = actions.files, !call.files.isEmpty {
                    ScrollView {
                        VStack(spacing: 6) { ForEach(call.files) { FileRow(file: $0, remove: files.remove) } }
                    }
                    .scrollBounceBehavior(.basedOnSize).frame(maxHeight: height * 0.14).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 10)
                }
                if let index = answerIndex {
                    let answer = call.answers[index]
                    Group {
                        if foldedAnswer == answer.id, heldAnswer == nil {
                            FoldedAnswer(answer: answer) { foldedAnswer = nil; openedAnswer = answer.id }
                        } else {
                            AnswerCard(answer: answer, isCurrent: index == currentIndex, maxHeight: height * 0.5, copy: actions.copy) { heldAnswer = nil }
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    // The user may still be reading it out, so it waits a little after they start talking.
                    .task(id: FoldKey(id: answer.id, isSpent: answer.isSpent)) {
                        guard answer.isSpent, openedAnswer != answer.id else { return }
                        try? await Task.sleep(for: .seconds(foldDelay))
                        if !Task.isCancelled { foldedAnswer = answer.id }
                    }
                }
                if let lookup = call.lookups.last, lookup.id != hiddenLookup {
                    LookupCard(lookup: lookup, maxHeight: height * 0.3) { hiddenLookup = lookup.id }
                        .padding(.horizontal, 12).padding(.bottom, 12)
                }
                if tab == .notes {
                    if !call.notes.followUps.isEmpty { FollowUps(items: Array(call.notes.followUps.prefix(2))) }
                    NotesTab(call: call).frame(maxHeight: .infinity)
                } else {
                    TranscriptTab(lines: call.transcript).frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: answerIndex)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: foldedAnswer)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: call.lookups.last?.id)
            footer
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 420, idealHeight: 740)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .background(Theme.window)
        .background { shortcuts }
        .modifier(TakesFiles(actions: takesFiles ? actions.files : nil, isPicking: $isPicking))
        .tint(Theme.accent)
    }

    private var currentIndex: Int? { call.answers.firstIndex { $0.id == call.currentAnswerID } ?? call.answers.indices.last }
    private var answerIndex: Int? { call.answers.firstIndex { $0.id == heldAnswer } ?? currentIndex }
    private var canAsk: Bool { call.status == .listening && call.hasClaude }
    /// Not once the call is over: the files go with it.
    private var takesFiles: Bool { ![.preparing, .finishing].contains(call.status) }
    /// One at a time.
    private var canLookUpNow: Bool { canAsk && call.canLookUp && call.lookups.last?.state != .looking }

    private func stepAnswer(by step: Int) {
        guard let index = answerIndex, call.answers.indices.contains(index + step) else { return }
        heldAnswer = index + step == currentIndex ? nil : call.answers[index + step].id
    }

    private func catchingUp(_ late: CatchingUp) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(late.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Text(late.detail).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .card()
        .accessibilityElement(children: .combine)
    }

    private func ending(at date: Date) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("The call seems to be over").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Writing the notes in \(Text(timerInterval: Date.now...max(date, .now), countsDown: true, showsHours: false).monospacedDigit())")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 4)
            Button("Keep listening", action: actions.keepListening).buttonStyle(PillButtonStyle())
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .card()
        .accessibilityElement(children: .contain)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            ListeningIndicator(status: call.status)
            ElapsedTime(clock: call.clock)
            Spacer(minLength: 0)
            if call.status == .paused, let resume = actions.resume {
                Button("Resume", systemImage: "play.fill", action: resume).buttonStyle(PillButtonStyle())
            }
            Button("Stop", systemImage: "stop.fill", action: actions.stop)
                .buttonStyle(PillButtonStyle()).fixedSize().help("Stop and write up the notes (⌘.)").keyboardShortcut(".")
                .disabled(call.status == .preparing || call.status == .finishing)
            if actions.files != nil {
                Button("Add files…", systemImage: "paperclip") { isPicking = true }
                    .buttonStyle(IconButtonStyle()).disabled(!takesFiles)
                    .help("Add files that \(Brand.current.name) looks in during the call. You can also drop them here.")
            }
            menu
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
    }

    /// Always in sight, so it is plain whether answers will come by themselves. Off, they still come when asked for.
    private var answersSwitch: some View {
        HStack(spacing: 14) {
            Toggle("Proactive mode", isOn: Binding { call.answersAutomatically } set: { actions.answerAutomatically($0) })
                .toggleStyle(PillSwitchStyle())
                .help("Suggests answers when someone asks you a question")
                .accessibilityHint("Suggests answers when someone asks you a question")
            if let lookUp = actions.lookUp, call.canLookUp {
                Button("Look it up", systemImage: "magnifyingglass", action: lookUp)
                    .buttonStyle(PillButtonStyle()).fixedSize().disabled(!canLookUpNow)
                    .help("Look up what was just said (⌘K)")
                    .accessibilityHint("Looks up what was just said")
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    /// Stays all through the call, or it would look as if the others on a call said nothing.
    private func microphoneOnly(_ reason: MicrophoneOnly) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "mic.fill").font(.system(size: 11)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Only the microphone is heard").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Group {
                    switch reason {
                    case .chosen: Text("You chose this for people in one room. No app is recorded.")
                    case .noPermission: Text("\(Brand.current.name) isn't allowed to record the sound of apps, so others on a call may be missing.")
                    }
                    if !call.knowsUserVoice, call.answersAutomatically, call.hasClaude {
                        Text("\(Brand.current.name) doesn't know your voice yet, so answers only come when you ask for one.")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var menu: some View {
        Menu {
            Button("Answer what was just said", action: actions.answerNow).disabled(!canAsk)
            if call.answers.count > 1 {
                Button("Earlier answer") { stepAnswer(by: -1) }.disabled(answerIndex == 0)
                Button("Later answer") { stepAnswer(by: 1) }.disabled(answerIndex == call.answers.count - 1)
            }
            Divider()
            Button("Update the summary now", action: actions.updateNotes).disabled(!canAsk || call.isUpdatingNotes)
            if let pause = actions.pause { Button("Pause listening", action: pause).disabled(call.status != .listening) }
            if !call.lookupPlaces.isEmpty, let setLooksThingsUp = actions.setLooksThingsUp {
                Divider()
                Toggle("Look things up", isOn: Binding { call.looksThingsUp } set: { setLooksThingsUp($0) })
                if call.lookupPlaces.web, let setSearchesWeb = actions.setSearchesWeb {
                    Toggle("Search the web too", isOn: Binding { call.searchesWeb } set: { setSearchesWeb($0) }).disabled(!call.looksThingsUp)
                }
            }
            if let setLanguage = actions.setLanguage {
                Picker("Language", selection: Binding { call.language } set: { setLanguage($0) }) {
                    ForEach(LanguageSetting.own) { option in
                        Text(option == .automatic ? call.detectedLanguage.map { String(localized: "Automatic (\($0.label) now)") } ?? option.label : option.label).tag(option)
                    }
                }
            }
            if let share = actions.share {
                Picker("I'm sharing", selection: Binding { call.sharingID } set: { share($0) }) {
                    Text("Nothing").tag(ShareSource.ID?.none)
                    Section("Windows") { sources(.window) }
                    Section("Displays") { sources(.display) }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(IconButtonStyle())
        .fixedSize()
        .help("More")
    }

    private func sources(_ kind: ShareSource.Kind) -> some View {
        ForEach(call.shareSources.filter { $0.kind == kind }) { Text($0.name).tag(Optional($0.id)) }
    }

    /// Shortcuts inside a closed menu don't fire, so they live on buttons nobody sees.
    private var shortcuts: some View {
        Group {
            Button(String()) { if canAsk { actions.answerNow() } }.keyboardShortcut(.return)
            Button(String()) { if canAsk && !call.isUpdatingNotes { actions.updateNotes() } }.keyboardShortcut("r")
            Button(String()) { if canLookUpNow { actions.lookUp?() } }.keyboardShortcut("k")
            Button(String()) { stepAnswer(by: -1) }.keyboardShortcut("[")
            Button(String()) { stepAnswer(by: 1) }.keyboardShortcut("]")
            if let toggle = call.status == .paused ? actions.resume : call.status == .listening ? actions.pause : nil {
                Button(String(), action: toggle).keyboardShortcut("p")
            }
        }
        .opacity(0).accessibilityHidden(true)
    }

    // MARK: Footer

    /// The last line heard shows that Baruch is keeping up, and opens the transcript.
    private var footer: some View {
        Button { tab = tab == .notes ? .transcript : .notes } label: {
            let line = call.transcript.last
            HStack(spacing: 6) {
                if tab == .transcript {
                    Text("Back to the summary").foregroundStyle(Theme.brandText)
                    Spacer()
                    LevelMeters(active: call.status == .listening, microphoneOnly: call.microphoneOnly != nil, levels: levels)
                } else {
                    Text(line?.text ?? String(localized: "Nothing heard yet")).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                }
            }
            .font(.system(size: 11))
            .directed(by: tab == .notes ? line?.text ?? "" : "")
            .environment(\.blockLanguage, tab == .notes ? line?.language : nil)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider().overlay(Theme.border) }
        .help(tab == .notes ? "Show the transcript" : "Show the summary")
        .accessibilityLabel(tab == .notes ? "Show transcript" : "Show summary")
    }
}

private struct LevelMeters: View {
    let active: Bool
    let microphoneOnly: Bool
    let levels: @MainActor () -> AudioLevels

    var body: some View {
        let now = active ? levels() : AudioLevels()
        LevelMeter(side: .me, label: microphoneOnly ? String(localized: "Microphone") : Side.me.label, level: now.me)
        if !microphoneOnly { LevelMeter(side: .them, label: Side.them.label, level: now.them) }
    }
}

// MARK: Suggested answer

/// An answer the user has used, out of the way but one click from coming back.
private struct FoldedAnswer: View {
    let answer: SuggestedAnswer
    let open: @MainActor () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.brandText)
                Text(answer.question ?? answer.text).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            .directed(by: answer.question ?? answer.text)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Theme.fill, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show this answer again")
        .accessibilityLabel(String(localized: "Answered: \(answer.question ?? answer.text)"))
    }
}

/// As tall as what it says, up to `maxHeight`: one line for a quick question, a list of hints for a big one.
private struct AnswerCard: View {
    let answer: SuggestedAnswer
    let isCurrent: Bool
    let maxHeight: CGFloat
    let copy: @MainActor (String) -> Void
    let showCurrent: @MainActor () -> Void
    @State private var contentHeight: CGFloat = 20
    @State private var hasMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(answer.question ?? String(localized: "Suggested answer"))
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .directed(by: answer.question ?? "")
                    .help(answer.question ?? "")
                    .accessibilityLabel(answer.question.map { String(localized: "They asked: \($0)") } ?? String(localized: "Suggested answer"))
                    .padding(.top, 7)
                if !isCurrent { Button("Back to current", action: showCurrent).buttonStyle(PillButtonStyle(kind: .quiet)).fixedSize() }
                CopyButton { copy(answer.hints.isEmpty ? answer.text : answer.hints.map { "- \($0.text)" }.joined(separator: "\n")) }
                    .buttonStyle(IconButtonStyle()).help("Copy this answer")
                    .opacity(answer.state == .done ? 1 : 0).disabled(answer.state != .done)
            }
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, maxHeight))
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 4 } action: { hasMore = $1 }
            .mask {
                // A fade at the bottom says there is more to scroll to.
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(hasMore && contentHeight > maxHeight ? 0.05 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(28, contentHeight))
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.top, 6).padding(.bottom, 14)
        .card(fill: Theme.brandWash, border: Theme.brandBorder)
        .id(answer.id)
        .transition(.opacity)
    }

    @ViewBuilder private var content: some View {
        if case .failed(let reason) = answer.state {
            Text(reason).font(.system(size: 13)).foregroundStyle(Theme.redText)
        } else if !answer.hints.isEmpty {
            hints
        } else if answer.text.isEmpty && answer.state != .notSure {
            Text("Thinking…").font(.system(size: 14)).foregroundStyle(Theme.muted)
        } else {
            answerText
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(answer.isSpent ? Theme.muted : answer.state == .notSure ? Theme.body : Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .directed(by: answer.text)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    /// Covered points are ticked and fade; the next one stands out.
    private var hints: some View {
        let next = answer.hints.firstIndex { !$0.isCovered }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(answer.hints.enumerated()), id: \.offset) { index, hint in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: hint.isCovered ? "checkmark" : index == next ? "arrow.forward" : "circle.fill")
                        .font(.system(size: hint.isCovered || index == next ? 10 : 4, weight: .semibold))
                        .foregroundStyle(hint.isCovered ? Theme.muted : Theme.brandText)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(hint.text)
                        .font(.system(size: 13, weight: index == next ? .medium : .regular))
                        .foregroundStyle(hint.isCovered ? Theme.muted : index == next ? Theme.text : Theme.body)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel(hint.isCovered ? String(localized: "Covered: \(hint.text)") : hint.text)
                }
                .directed(by: hint.text)
            }
        }
        .environment(\.blockLanguage, CallTextDirection.language(of: answer.hints.map(\.text)))
        .animation(reduceMotion || answer.state == .streaming ? nil : .easeOut(duration: 0.25), value: answer.hints)
    }

    private var answerText: Text {
        guard answer.state == .streaming else { return Text(answer.text) }
        var caret = AttributedString(" ▍")
        caret.foregroundColor = Theme.accent
        return Text(AttributedString(answer.text) + caret)
    }
}

// MARK: Looked up

/// What was found while people talked. It looks unlike an answer, because it isn't something to say.
private struct LookupCard: View {
    let lookup: LookedUp
    let maxHeight: CGFloat
    let hide: @MainActor () -> Void
    @State private var contentHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SectionLabel("Looked up")
                if !lookup.query.isEmpty {
                    Label(place.words, systemImage: place.icon)
                        .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if lookup.state != .looking {
                    Button("Hide", systemImage: "xmark", action: hide).buttonStyle(IconButtonStyle()).help("Hide this result")
                }
            }
            .frame(minHeight: 28)
            if !lookup.query.isEmpty {
                Text(lookup.query).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
                    .directed(by: lookup.query).help(lookup.query)
                    .accessibilityLabel(String(localized: "Looked for: \(lookup.query)"))
            }
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, maxHeight))
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 12)
        .card()
        .accessibilityElement(children: .contain)
        .id(lookup.id)
        .transition(.opacity)
    }

    private var place: (words: LocalizedStringKey, icon: String) {
        switch lookup.place {
        case .accounts: ("In your accounts", "tray.full")
        case .web: ("On the web", "globe")
        case .files: ("In your files", "doc.text")
        case .call: ("About this call", "text.magnifyingglass")
        }
    }

    @ViewBuilder private var content: some View {
        switch lookup.state {
        case .looking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking it up…").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
        case .nothing: Text("Nothing found.").font(.system(size: 13)).foregroundStyle(Theme.muted)
        case .failed(let reason):
            Text(reason).font(.system(size: 13)).foregroundStyle(Theme.redText).fixedSize(horizontal: false, vertical: true)
        case .found: LookedUpFacts(facts: lookup.facts)
        }
    }
}

// MARK: Notes

private struct NotesTab: View {
    let call: LiveCall
    /// What is on screen while the user is scrolled down; nil shows `notes` as they change.
    @State private var held: LiveNotes?
    @State private var scroll = ScrollPosition()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notes: LiveNotes { call.notes }
    private var shown: LiveNotes { held ?? notes }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if shown.summary.isEmpty {
                    Text(call.hasClaude ? "The first summary comes after about a minute." : "The summary starts once the assistant is ready. The transcript is being saved.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                } else {
                    section("So far") { SummaryText(text: shown.summary, spacing: 6) }
                }
                if !shown.decisions.isEmpty { section("Decided") { BulletList(items: shown.decisions, size: 12) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { _, scrolled in
            held = scrolled ? shown : nil
        }
        .overlay(alignment: .top) {
            if let held, held != notes {
                Button("New notes", systemImage: "arrow.up") {
                    self.held = nil
                    scroll.scrollTo(edge: .top)
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shown)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            content()
        }
    }
}

/// Questions the user could ask, right under the answer, since both are things to say.
private struct FollowUps: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("You could ask")
            ForEach(Array(items.enumerated()), id: \.offset) { _, text in
                Text(text)
                    .font(.system(size: 13)).foregroundStyle(Theme.text).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .directed(by: text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
        .environment(\.blockLanguage, CallTextDirection.language(of: items))
    }
}

// MARK: Transcript

private struct TranscriptTab: View {
    let lines: [TranscriptLine]
    /// Follows the newest line until the user scrolls up.
    @State private var following = true
    @State private var scroll = ScrollPosition()

    private struct Metrics: Equatable { var offset, bottomGap: CGFloat }

    var body: some View {
        if lines.isEmpty {
            Text("What people say appears here.").font(.system(size: 13)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                TranscriptList(lines: lines).padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollPosition($scroll)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(following ? .bottom : .top, for: .sizeChanges)
            .onScrollGeometryChange(for: Metrics.self) {
                Metrics(offset: $0.contentOffset.y, bottomGap: $0.contentSize.height - $0.visibleRect.maxY)
            } action: { old, new in
                // Growth only ever moves the offset down, so moving up means the user scrolled. The height can't be part
                // of the test: the lazy stack revises its estimate in the same update.
                if new.bottomGap < 4 { following = true } else if new.offset < old.offset { following = false }
            }
            .overlay(alignment: .bottom) {
                if !following {
                    Button("Latest", systemImage: "arrow.down") {
                        following = true
                        scroll.scrollTo(edge: .bottom)
                    }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                    .padding(.bottom, 12)
                }
            }
        }
    }
}
