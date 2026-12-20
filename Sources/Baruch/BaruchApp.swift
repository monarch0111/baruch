import BaruchCore
import BaruchNotes
import SwiftUI

@main
struct BaruchApp: App {
    @NSApplicationDelegateAdaptor(CleanExit.self) private var cleanExit
    @State private var session: CallSession

    init() {
        let session = CallSession()
        _session = State(initialValue: session)
        // Not tied to the window: macOS may not open one when the app starts in the background.
        Task { await AutomatedRun.runIfRequested(session) }
    }

    var body: some Scene {
        Window("Baruch", id: "main") {
            ContentView(session: session)
                .frame(minWidth: 380, minHeight: 420)
        }
        .defaultSize(width: 440, height: 640)
    }
}

struct ContentView: View {
    @Bindable var session: CallSession
    @AppStorage("setupDone") private var setupDone = false
    @State private var showSetup = false
    @State private var showTranscript = false

    var body: some View {
        VStack(spacing: 0) {
            controls.padding()
            if let error = session.error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom])
            }
            if let warning = session.silenceWarning {
                Label(warning, systemImage: "speaker.slash").font(.callout).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom])
            }
            Divider()
            Picker("View", selection: $showTranscript) {
                Text("Summary").tag(false)
                Text("Transcript").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().padding([.horizontal, .top])
            if showTranscript { transcript } else { SummaryView(session: session) }
        }
        .sheet(isPresented: $showSetup) { SetupView() }
        .task {
            guard !AutomatedRun.isRequested else { return }
            showSetup = !setupDone
            await session.refreshApps()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Meeting app", selection: $session.appID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(session.apps, id: \.bundleIdentifier) {
                        Text($0.applicationName).tag(Optional($0.bundleIdentifier))
                    }
                }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await session.refreshApps() } }
                    .labelStyle(.iconOnly)
            }
            Picker("Language", selection: $session.language) {
                ForEach(CallLanguage.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if session.language == .hebrew && !HebrewModel.isReady {
                Button("Improve Hebrew accuracy…") { showSetup = true }.buttonStyle(.link)
            }
        }
        .disabled(session.state != .idle)
        .safeAreaInset(edge: .bottom, spacing: 12) {
            HStack {
                switch session.state {
                case .idle:
                    Button("Start listening") { Task { await session.start() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.appID == nil)
                case .preparing: ProgressView().controlSize(.small); Text("Preparing…")
                case .listening:
                    Button("Stop") { Task { await session.stop() } }
                    Label("Listening", systemImage: "record.circle").foregroundStyle(.red)
                case .stopping: ProgressView().controlSize(.small); Text("Finishing…")
                }
                Spacer()
                if session.state == .listening { meter(.me); meter(.them) }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.plainText, forType: .string)
                }
                .disabled(session.lines.isEmpty)
            }
        }
    }

    private func meter(_ speaker: Speaker) -> some View {
        let active = (session.level[speaker] ?? 0) > 0.005
        return Label(speaker.rawValue, systemImage: active ? "waveform" : "minus")
            .font(.caption).foregroundStyle(active ? .primary : .secondary)
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(session.lines) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(line.speaker.rawValue) · \(line.time.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(line.speaker == .me ? .blue : .secondary)
                        Text(line.text)
                            .foregroundStyle(line.isFinal ? .primary : .secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: session.language == .hebrew ? .trailing : .leading)
                            .multilineTextAlignment(session.language == .hebrew ? .trailing : .leading)
                    }
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
    }
}
