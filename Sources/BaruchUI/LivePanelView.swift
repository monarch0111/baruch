import SwiftUI

/// What the live view can do. A nil action hides its control.
public struct LiveCallActions {
    var stop, answerNow, updateNotes: @MainActor () -> Void
    var answerAutomatically: @MainActor (Bool) -> Void
    var copy: @MainActor (String) -> Void
    var fix: @MainActor (Problem) -> Void
    var hide, float, pause, resume: (@MainActor () -> Void)?
    var share: (@MainActor (ShareSource.ID?) -> Void)?
    var setLanguage: (@MainActor (LanguageSetting) -> Void)?

    /// `hide` closes the floating panel and `float` opens it. `share(nil)` means the user stopped presenting.
    public init(stop: @escaping @MainActor () -> Void, answerNow: @escaping @MainActor () -> Void, updateNotes: @escaping @MainActor () -> Void,
                answerAutomatically: @escaping @MainActor (Bool) -> Void, copy: @escaping @MainActor (String) -> Void,
                fix: @escaping @MainActor (Problem) -> Void, hide: (@MainActor () -> Void)? = nil, float: (@MainActor () -> Void)? = nil,
                pause: (@MainActor () -> Void)? = nil, resume: (@MainActor () -> Void)? = nil,
                share: (@MainActor (ShareSource.ID?) -> Void)? = nil, setLanguage: (@MainActor (LanguageSetting) -> Void)? = nil) {
        (self.stop, self.answerNow, self.updateNotes, self.answerAutomatically) = (stop, answerNow, updateNotes, answerAutomatically)
        (self.copy, self.fix, self.hide, self.float) = (copy, fix, hide, float)
        (self.pause, self.resume, self.share, self.setLanguage) = (pause, resume, share, setLanguage)
    }
}

/// The call while it runs: the summary first, suggested answers always in view, the transcript behind a tab.
/// One column in the floating side panel, two in the main window. The answer has its own fixed space, so nothing moves
/// while it is written, and notes hold still while scrolled.
public struct LivePanelView: View {
    let call: LiveCall
    let levels: @MainActor () -> AudioLevels
    let actions: LiveCallActions
    @State private var tab: Tab

    public enum Tab: Sendable { case notes, transcript }

    /// `levels` is a closure because it changes many times a second: only the meters read it, so only they redraw.
    public init(_ call: LiveCall, levels: @escaping @MainActor () -> AudioLevels, tab: Tab = .notes, actions: LiveCallActions) {
        (self.call, self.levels, self.actions) = (call, levels, actions)
        self._tab = State(initialValue: tab)
    }

    public var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            VStack(spacing: 0) {
                header
                ForEach(call.problems, id: \.self) {
                    ProblemBanner($0, compact: true, onFix: actions.fix).padding(.horizontal, 12).padding(.bottom, 10)
                }
                if wide {
                    HStack(alignment: .top, spacing: 4) {
                        VStack(spacing: 0) {
                            tabs
                            selectedTab(showsFollowUps: false)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        VStack(alignment: .leading, spacing: 16) {
                            answer(height: 300)
                            ScrollView { FollowUps(items: call.notes.followUps).padding(.horizontal, 1).padding(.bottom, 12) }.scrollBounceBehavior(.basedOnSize)
                        }
                        .frame(width: min(380, geo.size.width * 0.44))
                        .padding(.trailing, 16).padding(.top, 12)
                    }
                } else {
                    tabs
                    selectedTab(showsFollowUps: true).frame(maxHeight: .infinity)
                    answer(height: 236).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
                }
                if tab == .notes { lastHeard }
            }
        }
        .frame(minWidth: 380, idealWidth: 400, minHeight: 560, idealHeight: 740)
        .background(Theme.window)
        .tint(Theme.accent)
    }

    @ViewBuilder private func selectedTab(showsFollowUps: Bool) -> some View {
        if tab == .notes {
            NotesTab(call: call, showsFollowUps: showsFollowUps, canUpdate: canAsk, update: actions.updateNotes)
        } else {
            TranscriptTab(lines: call.transcript)
        }
    }

    private func answer(height: CGFloat) -> some View {
        AnswerSlot(answers: call.answers, automatic: call.answersAutomatically, canAsk: canAsk, height: height, actions: actions)
    }

    private var canAsk: Bool { call.status == .listening && call.hasClaude }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ListeningIndicator(status: call.status)
                ElapsedTime(clock: call.clock)
                Spacer()
                if call.status == .paused, let resume = actions.resume {
                    Button("Resume", systemImage: "play.fill", action: resume)
                        .buttonStyle(PillButtonStyle()).keyboardShortcut("p")
                } else if let pause = actions.pause {
                    Button("Pause", systemImage: "pause.fill", action: pause)
                        .buttonStyle(IconButtonStyle()).help("Pause listening (⌘P)").keyboardShortcut("p")
                        .disabled(call.status != .listening)
                }
                Button("Stop", systemImage: "stop.fill", action: actions.stop)
                    .buttonStyle(PillButtonStyle()).help("Stop and write up the notes (⌘.)").keyboardShortcut(".")
                    .disabled(call.status == .preparing || call.status == .finishing)
                if let float = actions.float {
                    Button("Float over the meeting", systemImage: "pip", action: float)
                        .buttonStyle(IconButtonStyle()).help("Show this in a small panel that stays on top of the meeting")
                }
                if let hide = actions.hide {
                    Button("Hide panel", systemImage: "chevron.right.2", action: hide)
                        .buttonStyle(IconButtonStyle()).help("Hide the panel (⌘W). Baruch keeps listening.").keyboardShortcut("w")
                }
            }
            HStack(spacing: 4) {
                Text(call.title).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).help(call.title)
                Spacer(minLength: 0)
                if let setLanguage = actions.setLanguage {
                    LanguageMenu(title: languageLabel, setting: call.language, detected: call.detectedLanguage, choose: setLanguage)
                        .help(call.language == .automatic ? "Language is detected automatically. Click to correct it." : "Language is set by you. Click to change it.")
                        .accessibilityLabel("Language: \(languageLabel)")
                } else {
                    Text(languageLabel).font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.trailing, 4)
                        .accessibilityLabel("Language: \(languageLabel)")
                }
                if let share = actions.share { shareMenu(share) }
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
    }

    private var languageLabel: String {
        call.language == .automatic ? call.detectedLanguage?.label ?? "Detecting…" : call.language.label
    }

    private var sharing: ShareSource? { call.shareSources.first { $0.id == call.sharingID } }

    private func shareMenu(_ share: @escaping @MainActor (ShareSource.ID?) -> Void) -> some View {
        Menu {
            Picker("What you're sharing", selection: Binding { call.sharingID } set: { share($0) }) {
                Text("I'm not sharing").tag(ShareSource.ID?.none)
                Section("Windows") { sources(.window) }
                Section("Displays") { sources(.display) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: sharing == nil ? "rectangle.on.rectangle" : "rectangle.inset.filled.on.rectangle")
                Text(sharing == nil ? "I'm sharing" : "Sharing")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(ShareButtonStyle(active: sharing != nil))
        .fixedSize()
        .help(sharing.map { "Reading \($0.name)" } ?? "Tell Baruch which window or display you're presenting")
        .accessibilityLabel(sharing.map { "Sharing \($0.name)" } ?? "I'm sharing")
    }

    private func sources(_ kind: ShareSource.Kind) -> some View {
        ForEach(call.shareSources.filter { $0.kind == kind }) { Text($0.name).tag(Optional($0.id)) }
    }

    // MARK: Lower half

    private var tabs: some View {
        HStack(spacing: 12) {
            PillTabs(title: "Show", options: [("Notes", .notes), ("Transcript", .transcript)], selection: $tab)
            Spacer()
            LevelMeters(active: call.status == .listening, levels: levels)
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 12)
    }

    /// One fixed line, so it is clear Baruch is keeping up without opening the transcript.
    private var lastHeard: some View {
        Button { tab = .transcript } label: {
            let line = call.transcript.last
            HStack(spacing: 6) {
                Text(line?.side.label ?? "").fontWeight(.semibold).foregroundStyle(line?.side == .me ? Theme.brandText : Theme.text)
                Text(line?.text ?? "Nothing heard yet").foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
            }
            .font(.system(size: 12))
            .directed(by: line?.text ?? "")
            .environment(\.blockLanguage, line?.language)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider().overlay(Theme.border) }
        .help("Show the transcript")
        .accessibilityLabel("Show transcript")
    }
}

private struct ShareButtonStyle: ButtonStyle {
    let active: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(active ? Theme.brandText : Theme.body)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(active ? Theme.brandTint : hovering ? Theme.fill : Theme.card, in: .capsule)
            .overlay(Capsule(style: .circular).strokeBorder(active ? Theme.brandBorder : Theme.border))
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }
}

// MARK: Suggested answer

private struct LevelMeters: View {
    let active: Bool
    let levels: @MainActor () -> AudioLevels

    var body: some View {
        let now = active ? levels() : AudioLevels()
        LevelMeter(side: .me, level: now.me)
        LevelMeter(side: .them, level: now.them)
    }
}

/// A fixed-height slot: streaming text fills it from the top, so nothing around it moves and read lines stay put.
/// Going back to an earlier answer holds it there until the user returns to the latest.
private struct AnswerSlot: View {
    let answers: [SuggestedAnswer]
    let automatic: Bool
    let canAsk: Bool
    let height: CGFloat
    let actions: LiveCallActions
    @State private var heldID: SuggestedAnswer.ID?
    @State private var hasMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var index: Int? { answers.firstIndex { $0.id == heldID } ?? answers.indices.last }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toolbar
            if let index {
                content(answers[index])
                    .id(answers[index].id)
                    .transition(reduceMotion ? .identity : .opacity)
            } else {
                empty
            }
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 12)
        .frame(height: height, alignment: .top)
        .card(fill: Theme.brandWash, border: Theme.brandBorder)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: index)
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                Text("Suggested answer").font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            .foregroundStyle(Theme.brandText)
            Spacer()
            if let index, answers.count > 1 {
                if index < answers.count - 1 {
                    Button("Latest") { heldID = nil }.buttonStyle(PillButtonStyle(kind: .primary)).help("Go to the latest question")
                }
                Button("Earlier answer", systemImage: "chevron.left") { heldID = answers[index - 1].id }
                    .disabled(index == 0).help("Earlier answer (⌘[)").keyboardShortcut("[")
                Text("\(index + 1) of \(answers.count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                Button("Later answer", systemImage: "chevron.right") {
                    heldID = index + 1 == answers.count - 1 ? nil : answers[index + 1].id
                }
                .disabled(index == answers.count - 1).help("Later answer (⌘])").keyboardShortcut("]")
            }
        }
        .buttonStyle(IconButtonStyle())
        .frame(height: 28)
    }

    private func content(_ answer: SuggestedAnswer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let question = answer.question {
                Text(question)
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .directed(by: question)
                    .help(question)
                    .accessibilityLabel("They asked: \(question)")
                    .padding(.bottom, 2)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if answer.state == .notSure { Chip(text: "Not sure", icon: "questionmark", tone: .amber) }
                    if case .failed(let reason) = answer.state {
                        Text(reason).font(.system(size: 13)).foregroundStyle(Theme.redText).frame(maxWidth: .infinity, alignment: .leading)
                    } else if answer.text.isEmpty && answer.state != .notSure {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").font(.system(size: 15)).foregroundStyle(Theme.muted)
                        }
                    } else {
                        answerText(answer)
                            .font(.system(size: answer.state == .notSure ? 15 : 17))
                            .lineSpacing(4)
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .directed(by: answer.text)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 4 } action: { hasMore = $1 }
            .mask {
                // A fade at the bottom says there is more to scroll to.
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(hasMore ? 0.05 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                if answer.state == .done { CopyButton { actions.copy(answer.text) }.buttonStyle(PillButtonStyle()) }
                Spacer()
                automaticToggle
                askButton
            }
            .frame(height: 28)
        }
    }

    private func answerText(_ answer: SuggestedAnswer) -> Text {
        guard answer.state == .streaming else { return Text(answer.text) }
        return Text("\(answer.text)\(Text(" ▍").foregroundStyle(Theme.accent))")
    }

    private var askButton: some View {
        Button("Answer now", systemImage: "sparkles", action: actions.answerNow)
            .buttonStyle(PillButtonStyle(kind: .quiet))
            .keyboardShortcut(.return)
            .help("Suggest an answer to what was just said (⌘↩)")
            .disabled(!canAsk)
    }

    private var automaticToggle: some View {
        Toggle("Automatic", isOn: Binding { automatic } set: { actions.answerAutomatically($0) })
            .toggleStyle(.switch).controlSize(.mini)
            .font(.system(size: 11)).foregroundStyle(Theme.muted)
            .help("Suggest an answer whenever the other side asks something")
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text(automatic ? "When they ask you something, an answer shows up here." : "Press Answer now when you want a suggestion.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            askButton
            automaticToggle
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
    }
}

// MARK: Notes

private struct NotesTab: View {
    let call: LiveCall
    let showsFollowUps: Bool
    let canUpdate: Bool
    let update: @MainActor () -> Void
    /// What is on screen while the user is scrolled down; nil shows `notes` as they change.
    @State private var held: LiveNotes?
    @State private var scroll = ScrollPosition()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notes: LiveNotes { call.notes }
    private var shown: LiveNotes { held ?? notes }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    summaryHeader
                    if shown.summary.isEmpty {
                        placeholder(call.hasClaude ? "A running summary appears after the first minute or so, then about every two minutes."
                                    : "The summary starts once Claude is ready. The transcript is being saved.")
                    } else {
                        Text(shown.summary)
                            .font(.system(size: 14)).foregroundStyle(Theme.text).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .directed(by: shown.summary)
                    }
                }
                if showsFollowUps { FollowUps(items: shown.followUps) }
                section("Decisions") {
                    if shown.decisions.isEmpty { placeholder("None yet.") } else { BulletList(items: shown.decisions) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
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

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            content()
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted)
    }

    private var summaryHeader: some View {
        HStack(spacing: 8) {
            SectionLabel("Summary so far")
            if let updated = call.notesUpdatedAt {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            if call.isUpdatingNotes {
                ProgressView().controlSize(.mini)
                Text("Updating…").font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                Button("Update now", systemImage: "arrow.clockwise", action: update)
                    .buttonStyle(PillButtonStyle(kind: .quiet)).disabled(!canUpdate)
                    .help("Add what was said since the last update (⌘R)").keyboardShortcut("r")
            }
        }
        .frame(height: 28)
    }
}

/// Questions the user could ask.
private struct FollowUps: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("You could ask")
            if items.isEmpty {
                Text("Questions worth asking show up as the call goes on.").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, text in
                Text(text)
                    .font(.system(size: 13)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .directed(by: text)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .card(radius: Theme.innerRadius)
            }
        }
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
