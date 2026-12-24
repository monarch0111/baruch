import SwiftUI

public struct PreCallActions {
    var start, refreshApps, improveHebrew, improveHindi, startMicrophoneOnly: @MainActor () -> Void
    var fix: @MainActor (Problem) -> Void
    var files: FileActions?
    var typeBackground: (@MainActor (String) -> Void)?

    /// Without `files` none can be added. `typeBackground` gets what the user writes in the background notes, and must put it
    /// in the setup; what comes from elsewhere never goes through it.
    public init(start: @escaping @MainActor () -> Void, refreshApps: @escaping @MainActor () -> Void,
                improveHebrew: @escaping @MainActor () -> Void, fix: @escaping @MainActor (Problem) -> Void,
                startMicrophoneOnly: @escaping @MainActor () -> Void, files: FileActions? = nil, typeBackground: (@MainActor (String) -> Void)? = nil,
                improveHindi: @escaping @MainActor () -> Void = {}) {
        (self.files, self.typeBackground, self.improveHindi) = (files, typeBackground, improveHindi)
        (self.start, self.refreshApps, self.improveHebrew, self.fix) = (start, refreshApps, improveHebrew, fix)
        self.startMicrophoneOnly = startMicrophoneOnly
    }
}

public struct PreCallView: View {
    let model: PreCall
    @Binding var setup: CallSetup
    let actions: PreCallActions
    @State private var showsDetails: Bool
    @State private var isOnCredit = false
    @State private var isPicking = false
    @Environment(\.layoutDirection) private var layoutDirection

    public init(_ model: PreCall, setup: Binding<CallSetup>, actions: PreCallActions) {
        (self.model, self._setup, self.actions) = (model, setup, actions)
        let filled = setup.wrappedValue
        self._showsDetails = State(initialValue: !filled.participants.isEmpty || !filled.background.isEmpty)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header.padding(.bottom, 4)
                ForEach(problems, id: \.self) { ProblemBanner($0, onFix: actions.fix, onMicrophoneOnly: canStartMicrophoneOnly ? actions.startMicrophoneOnly : nil) }
                form
                startButton
                if Brand.current.name != Self.ownName { credit }
            }
            .frame(maxWidth: 480)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .background(Theme.window)
        .modifier(TakesFiles(actions: actions.files, isPicking: $isPicking))
        .tint(Theme.accent)
    }

    private var header: some View {
        VStack(spacing: 0) {
            MarkTile()
            Text("Take notes on a call")
                .font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 14)
            Text("\(Brand.current.name) listens from your Mac. Nothing joins the meeting.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
    }

    private static let ownName = "Baruch"

    /// In another app only. Its mark keeps its own teal there.
    private var credit: some View {
        Link(destination: URL(string: "https://github.com/nelashvili/baruch")!) {
            HStack(spacing: 5) {
                BaruchGlyph().frame(width: 12, height: 12)
                Text("Powered by \(Self.ownName)").font(.system(size: 11)).foregroundStyle(Theme.muted).underline(isOnCredit)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isOnCredit = $0 }
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            appRow
            Divider().overlay(Theme.border)
            if let windows = selectedApp?.windows, !windows.isEmpty {
                row("Window") {
                    Picker("Window", selection: $setup.windowID) {
                        Text("Whichever is in front").tag(String?.none)
                        ForEach(windows) { Text($0.title).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 270, alignment: .trailing)
                }
                Divider().overlay(Theme.border)
            }
            row("Notes and answers", detail: "\(setup.provider.label) gets the live transcript.") {
                Picker("Notes and answers", selection: $setup.provider) {
                    ForEach(AssistantProvider.available) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .disabled(model.isStarting || model.isWaiting)
            }
            if setup.provider == .copilot {
                Text("On Free, Pro and Pro+ plans, GitHub may use what is sent to train its models, unless you turn that off in [GitHub’s Copilot settings](https://github.com/settings/copilot).")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider().overlay(Theme.border)
            if !model.lookupPlaces.isEmpty {
                switchRow("Look things up", detail: model.lookupPlaces.accounts ? "In your calendar, email, chat, files and past calls, during the call, also without a question. Read-only." : "During the call, when someone needs a fact.",
                          isOn: $setup.looksThingsUp)
                Divider().overlay(Theme.border)
                if setup.looksThingsUp, model.lookupPlaces.web {
                    switchRow("Search the web too", detail: "What to search for goes to a search service.", isOn: $setup.searchesWeb)
                    Divider().overlay(Theme.border)
                }
            }
            row("Language") {
                if setup.language == .hebrew && !model.hebrewModelReady {
                    Button("Improve Hebrew…", action: actions.improveHebrew)
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .help("Download a more accurate Hebrew model")
                } else if setup.language.modelLanguage == .hindi && !model.hindiModelReady {
                    Button("Improve Hindi…", action: actions.improveHindi)
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .help("Set up a more accurate Hindi model")
                }
                if model.languages.count > 3 {
                    Picker("Language", selection: $setup.language) { ForEach(model.languages) { Text($0.label).tag($0) } }.labelsHidden()
                } else {
                    PillTabs(title: "Language", options: model.languages.map { ($0.label, $0) }, selection: $setup.language)
                }
            }
            Divider().overlay(Theme.border)
            Button { showsDetails.toggle() } label: {
                row("Who's on it, and background") {
                    Image(systemName: "chevron.forward").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(showsDetails ? (layoutDirection == .leftToRight ? 90 : -90) : 0)).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Optional. Helps \(Brand.current.name) suggest better answers.")
            .accessibilityLabel("Who's on it, and background").accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
            if showsDetails {
                Divider().overlay(Theme.border)
                row("Your name") { field("Your name", prompt: "So \(Brand.current.name) knows when they ask you", text: $setup.userName) }
                Divider().overlay(Theme.border)
                row("Also on the call") { field("Also on the call", prompt: "Names, separated by commas", text: $setup.participants) }
                Divider().overlay(Theme.border)
                background
            }
            if let files = actions.files {
                Divider().overlay(Theme.border)
                row("Files", detail: "\(Brand.current.name) looks in them when the talk needs it.") {
                    Button("Add…") { isPicking = true }.buttonStyle(PillButtonStyle()).accessibilityLabel("Add files…")
                        .help("PDF, Word, RTF, Markdown or text. You can also drop files here, or write their path in the background notes.")
                }
                if !model.files.isEmpty {
                    VStack(spacing: 8) { ForEach(model.files) { FileRow(file: $0, remove: files.remove) } }
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
            }
        }
        .card()
        .tint(Theme.text)
        .disabled(model.isStarting)
        // A host can fill these in once the form is up.
        .onChange(of: setup.participants.isEmpty && setup.background.isEmpty) { if !$1 { showsDetails = true } }
    }

    private var appRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Meeting app").font(.system(size: 13)).foregroundStyle(Theme.text)
                Text(appReason).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            Menu {
                Picker("Meeting app", selection: source) {
                    Text("Automatic").tag(Source.automatic)
                    Label("Microphone only", systemImage: "mic").labelStyle(.titleAndIcon).tag(Source.microphone)
                    Divider()
                    ForEach(model.apps) { app in
                        Label { Text(app.name) } icon: { app.icon.map { Image(nsImage: $0.resized(to: 16)) } }
                            .labelStyle(.titleAndIcon)
                            .tag(Source.app(app.id))
                    }
                }
                .pickerStyle(.inline).labelsHidden()
                Divider()
                Button("Refresh This List", action: actions.refreshApps)
            } label: {
                Label { Text(sourceName) } icon: {
                    if setup.microphoneOnly { Image(systemName: "mic") } else { selectedApp?.icon.map { Image(nsImage: $0.resized(to: 16)) } }
                }
                    .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .accessibilityLabel("Meeting app").accessibilityValue(Text(verbatim: "\(sourceName). \(appReason)"))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 46)
    }

    private var sourceName: String {
        setup.microphoneOnly ? String(localized: "Microphone only") : selectedApp?.name ?? String(localized: "Automatic")
    }

    private var appReason: String {
        if setup.microphoneOnly { return String(localized: "People in this room") }
        if setup.appID != nil, selectedApp != nil { return String(localized: "Your choice") }
        return switch selectedApp == nil ? nil : model.automaticApp?.reason {
        case .microphone: String(localized: "Using the microphone now")
        case .sound: String(localized: "Playing sound now")
        case .lastTime: String(localized: "Used last time")
        case nil: String(localized: "Found when the call starts")
        }
    }

    private func row(_ label: LocalizedStringKey, detail: LocalizedStringKey? = nil, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize().accessibilityHidden(true)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.vertical, detail == nil ? 0 : 8)
            Spacer(minLength: 12)
            content()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
    }

    private func switchRow(_ label: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 13)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(PillSwitchStyle())
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 46)
    }

    private var background: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Background notes").font(.system(size: 13)).foregroundStyle(Theme.text).accessibilityHidden(true)
            TextEditor(text: Binding { setup.background } set: { text in
                if let type = actions.typeBackground { type(text) } else { setup.background = text }
            })
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .directed(by: setup.background)
                .frame(height: 68)
                .overlay(alignment: .topLeading) {
                    if setup.background.isEmpty {
                        Text(actions.files == nil ? "What the call is about, numbers you may need…" : "What the call is about, numbers you may need, the path of a file…")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                            .padding(.leading, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Background notes, optional")
                .padding(.horizontal, 6).padding(.vertical, 8)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
            ForEach(Array(model.typedFiles.enumerated()), id: \.offset) { _, file in
                Label {
                    Text(file.problem.map { "\(file.name): \($0)" } ?? String(localized: "Added \(file.name)")).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: file.problem == nil ? "checkmark" : "exclamationmark.triangle") }
                    .font(.system(size: 11)).foregroundStyle(file.problem == nil ? Theme.brandText : Theme.redText)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func field(_ label: LocalizedStringKey, prompt: LocalizedStringKey, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(prompt).foregroundStyle(Theme.muted))
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(label)
    }

    // MARK: Start

    private var startButton: some View {
        Button(action: actions.start) {
            HStack(spacing: 8) {
                if model.isStarting || model.isWaiting { ProgressView().controlSize(.small).environment(\.colorScheme, .dark).accessibilityHidden(true) }
                Text(model.isStarting ? "Getting ready…" : model.isWaiting ? "Waiting for your call. Click to cancel" : hasClaude ? "Start listening" : "Start transcript only")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PillButtonStyle(kind: .primary, large: true))
        .keyboardShortcut(.defaultAction)
        .disabled(!canStart)
    }

    private var selectedApp: MeetingApp? { setup.microphoneOnly ? nil : model.apps.first { $0.id == setup.appID ?? model.automaticApp?.id } }
    private var hasClaude: Bool {
        switch model.account {
        case .notInstalled, .notLoggedIn, .unavailable: false
        case .checking, .signedIn: true
        }
    }
    private var canStart: Bool {
        canStartMicrophoneOnly && !problems.contains(.screenRecordingPermission)
    }
    private var canStartMicrophoneOnly: Bool { !model.isStarting && !model.problems.contains(.microphonePermission) }

    /// The microphone alone needs no permission to record apps.
    private var problems: [Problem] { setup.microphoneOnly ? model.problems.filter { $0 != .screenRecordingPermission } : model.problems }

    private enum Source: Hashable { case automatic, microphone, app(MeetingApp.ID) }

    /// A window belongs to its app, so changing the app clears it.
    private var source: Binding<Source> {
        Binding { setup.microphoneOnly ? .microphone : setup.appID.map(Source.app) ?? .automatic } set: {
            setup.microphoneOnly = $0 == .microphone
            setup.appID = if case .app(let id) = $0 { id } else { nil }
            setup.windowID = nil
        }
    }
}

struct AppIcon: View {
    let app: MeetingApp
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = app.icon {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "video.fill").font(.system(size: size * 0.42)).foregroundStyle(Theme.brandText)
                    .frame(width: size, height: size)
                    .background(Theme.brandTint, in: .rect(cornerRadius: size / 4, style: .continuous))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private extension NSImage {
    /// Menus draw images at their own size.
    func resized(to side: CGFloat) -> NSImage {
        let copy = self.copy() as! NSImage
        copy.size = NSSize(width: side, height: side)
        return copy
    }
}
