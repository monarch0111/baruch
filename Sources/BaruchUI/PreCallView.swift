import SwiftUI

public struct PreCallActions {
    var start, refreshApps, improveHebrew: @MainActor () -> Void
    var fix: @MainActor (Problem) -> Void

    public init(start: @escaping @MainActor () -> Void, refreshApps: @escaping @MainActor () -> Void,
                improveHebrew: @escaping @MainActor () -> Void, fix: @escaping @MainActor (Problem) -> Void) {
        (self.start, self.refreshApps, self.improveHebrew, self.fix) = (start, refreshApps, improveHebrew, fix)
    }
}

public struct PreCallView: View {
    let model: PreCall
    @Binding var setup: CallSetup
    let actions: PreCallActions
    @State private var dismissedAppID: MeetingApp.ID?

    public init(_ model: PreCall, setup: Binding<CallSetup>, actions: PreCallActions) {
        (self.model, self._setup, self.actions) = (model, setup, actions)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header.padding(.bottom, 4)
                if let detected { offer(detected) }
                ForEach(model.problems, id: \.self) { ProblemBanner($0, onFix: actions.fix) }
                form
                footer
            }
            .frame(maxWidth: 480)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .background(Theme.window)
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
            Text("Baruch listens from your Mac. Nothing joins the meeting.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .padding(.top, 4)
        }
    }

    // MARK: Detected call

    private var detected: MeetingApp? {
        model.apps.first { $0.id == model.detectedAppID && $0.id != dismissedAppID }
    }

    private func offer(_ app: MeetingApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(app: app, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("On a call in \(app.name)?")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text("It just started using the microphone.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            Button("Not now") { dismissedAppID = app.id }.buttonStyle(PillButtonStyle(kind: .quiet))
            Button("Start") {
                if setup.appID != app.id {
                    setup.appID = app.id
                    setup.windowID = nil
                }
                actions.start()
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .disabled(!canStart)
            .accessibilityLabel("Start notes for \(app.name)")
        }
        .padding(12)
        .card(fill: Theme.brandWash, border: Theme.brandBorder)
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Meeting app") {
                Picker("Meeting app", selection: appSelection) {
                    Text("Choose…").tag(MeetingApp.ID?.none)
                    ForEach(model.apps) { app in
                        Label { Text(app.name) } icon: { app.icon.map { Image(nsImage: $0.resized(to: 16)) } }
                            .labelStyle(.titleAndIcon)
                            .tag(Optional(app.id))
                    }
                }
                .labelsHidden().fixedSize()
                Button("Refresh the list of apps", systemImage: "arrow.clockwise", action: actions.refreshApps)
                    .buttonStyle(IconButtonStyle())
                    .help("Refresh the list of apps")
            }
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
            row("Language") {
                if setup.language == .hebrew && !model.hebrewModelReady {
                    Button("Improve Hebrew…", action: actions.improveHebrew)
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .help("Download a more accurate Hebrew model")
                }
                PillTabs(title: "Language", options: languages.map { ($0.label, $0) }, selection: $setup.language)
            }
            Divider().overlay(Theme.border)
            row("Your name") { field("Your name", prompt: "So Baruch knows when they ask you", text: $setup.userName) }
            Divider().overlay(Theme.border)
            row("Also on the call") { field("Also on the call", prompt: "Optional: names, separated by commas", text: $setup.participants) }
            Divider().overlay(Theme.border)
            background
            Divider().overlay(Theme.border)
            row("Claude account") { account }
        }
        .card()
        .tint(Theme.text)
        .disabled(model.isStarting)
    }

    private func row(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize().accessibilityHidden(true)
            Spacer(minLength: 12)
            content()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
    }

    private var background: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("Background notes").font(.system(size: 13)).foregroundStyle(Theme.text)
                Text("Optional").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .accessibilityHidden(true)
            TextEditor(text: $setup.background)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .directed(by: setup.background)
                .frame(height: 68)
                .overlay(alignment: .topLeading) {
                    if setup.background.isEmpty {
                        Text("What the call is about, numbers you may need…")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                            .padding(.leading, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Background notes, optional")
                .padding(.horizontal, 6).padding(.vertical, 8)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private var account: some View {
        switch model.account {
        case .checking:
            ProgressView().controlSize(.small)
            Text("Checking…").font(.system(size: 13)).foregroundStyle(Theme.muted)
        case .signedIn(let name, let detail):
            HStack(spacing: 8) {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                if let detail { Chip(text: detail) }
            }
            .accessibilityElement(children: .combine)
        case .notInstalled: Chip(text: "Not installed", icon: "exclamationmark.triangle.fill", tone: .amber)
        case .notLoggedIn: Chip(text: "Not logged in", icon: "exclamationmark.triangle.fill", tone: .amber)
        }
    }

    private var languages: [LanguageSetting] { model.offersAutomaticLanguage ? LanguageSetting.allCases : [.english, .hebrew] }

    private func field(_ label: String, prompt: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(prompt).foregroundStyle(Theme.muted))
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(label)
    }

    // MARK: Start

    private var footer: some View {
        VStack(spacing: 12) {
            Button(action: actions.start) {
                HStack(spacing: 8) {
                    if model.isStarting { ProgressView().controlSize(.small).environment(\.colorScheme, .dark) }
                    Text(model.isStarting ? "Getting ready…" : hasClaude ? "Start listening" : "Start transcript only")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(kind: detected == nil ? .primary : .secondary, large: true))
            .keyboardShortcut(.defaultAction)
            .disabled(selectedApp == nil || !canStart)
            Text(hasClaude ? "Sound stays on this Mac. The transcript goes to the Claude account above. Tell people you're taking notes."
                 : "Sound stays on this Mac. Tell people you're taking notes.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedApp: MeetingApp? { model.apps.first { $0.id == setup.appID } }
    private var hasClaude: Bool { model.account != .notInstalled && model.account != .notLoggedIn }
    private var canStart: Bool {
        !model.isStarting && !model.problems.contains(.microphonePermission) && !model.problems.contains(.screenRecordingPermission)
    }

    /// A window belongs to its app, so changing the app clears it.
    private var appSelection: Binding<MeetingApp.ID?> {
        Binding { setup.appID } set: {
            setup.appID = $0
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
