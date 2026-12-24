import SwiftUI

/// Sets up the Whisper model of one language. Asked once after installing for Hebrew; can be reopened later.
public struct HebrewSetupView: View {
    public struct Actions {
        var download, cancelDownload, checkWhisper, close: @MainActor () -> Void
        /// `close` covers "Not now", "Done" and "Continue in the background".
        public init(download: @escaping @MainActor () -> Void, cancelDownload: @escaping @MainActor () -> Void,
                    checkWhisper: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void) {
            (self.download, self.cancelDownload, self.checkWhisper, self.close) = (download, cancelDownload, checkWhisper, close)
        }
    }

    let model: HebrewSetup
    let actions: Actions

    public init(_ model: HebrewSetup, actions: Actions) { (self.model, self.actions) = (model, actions) }

    public var body: some View {
        VStack(spacing: 0) {
            MarkTile()
            title
                .font(.system(size: 20, weight: .semibold)).tracking(-0.3)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 16)
            explanation
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            if !isReady {
                VStack(alignment: .leading, spacing: 0) {
                    modelRow
                    Divider().overlay(Theme.border)
                    whisperRow
                }
                .card()
                .padding(.top, 20)
            }
            buttons.padding(.top, 20)
        }
        .padding(28)
        .frame(width: 440)
        .background(Theme.card)
        .tint(Theme.accent)
    }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isHindi && model.canDownload {
                stepHeader(String(localized: "Hindi model"), detail: "\(model.gigabytes, specifier: "%.1f") GB download", done: model.download == .done)
            } else if isHindi {
                stepHeader(String(localized: "Hindi model"), detail: "Whisper, in ggml format", done: model.download == .done)
            } else {
                stepHeader(String(localized: "Hebrew model"), detail: "1.6 GB download", done: model.download == .done)
            }
            if !model.canDownload, model.download != .done {
                Text("Put the model file here, then check again:").font(.system(size: 12)).foregroundStyle(Theme.body)
                CommandRow(command: model.modelPath)
            }
            switch model.download {
            case .running(let progress):
                HStack(spacing: 10) {
                    ProgressView(value: progress).progressViewStyle(PillProgressStyle())
                        .accessibilityLabel(isHindi ? "Downloading the Hindi model" : "Downloading the Hebrew model")
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 34, alignment: .trailing)
                    Button("Cancel download", systemImage: "xmark", action: actions.cancelDownload)
                        .buttonStyle(IconButtonStyle()).help("Cancel download")
                }
            case .failed(let reason):
                Text(reason).font(.system(size: 12)).foregroundStyle(Theme.redText).fixedSize(horizontal: false, vertical: true)
            case .notStarted, .done: EmptyView()
            }
        }
        .padding(14)
    }

    private var whisperRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            stepHeader("whisper-cpp", detail: "Runs the model", done: model.hasWhisper)
            if !model.hasWhisper {
                Text("Paste this in Terminal, then check again:").font(.system(size: 12)).foregroundStyle(Theme.body)
                CommandRow(command: "brew install whisper-cpp")
                Button("Check again", action: actions.checkWhisper).buttonStyle(PillButtonStyle())
            }
        }
        .padding(14)
    }

    private func stepHeader(_ title: String, detail: LocalizedStringKey, done: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
            Spacer()
            if done { Chip(text: String(localized: "Done"), icon: "checkmark", tone: .green) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var buttons: some View {
        if isReady {
            wide("Done", kind: .primary, action: actions.close).keyboardShortcut(.defaultAction)
        } else {
            VStack(spacing: 8) {
                switch model.download {
                case .notStarted where !model.canDownload: wide("Check again", kind: .primary, action: actions.checkWhisper).keyboardShortcut(.defaultAction)
                case .notStarted where isHindi: wide("Download Hindi model", kind: .primary, action: actions.download).keyboardShortcut(.defaultAction)
                case .notStarted: wide("Download Hebrew model", kind: .primary, action: actions.download).keyboardShortcut(.defaultAction)
                case .failed: wide("Try again", kind: .primary, action: actions.download).keyboardShortcut(.defaultAction)
                case .running, .done: EmptyView()
                }
                wide(closeTitle, kind: .secondary, action: actions.close).keyboardShortcut(.cancelAction)
                Text("You can do this later from the new call screen.").font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 4)
            }
        }
    }

    private func wide(_ title: LocalizedStringKey, kind: PillButtonStyle.Kind, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(PillButtonStyle(kind: kind, large: true))
    }

    private var isReady: Bool { model.hasWhisper && model.download == .done }
    private var isHindi: Bool { model.language == .hindi }

    private var title: Text {
        switch (isHindi, isReady) {
        case (true, true): Text("Hindi is ready")
        case (true, false): Text("Do you have calls in Hindi?")
        case (false, true): Text("Hebrew is ready")
        case (false, false): Text("Do you have calls in Hebrew?")
        }
    }

    private var explanation: Text {
        switch (isHindi, isReady) {
        case (true, true): Text("Hindi is now transcribed with the Whisper model tuned for Hindi.")
        case (true, false): Text("A Whisper model tuned for Hindi runs on this Mac, and gets fewer Hindi words wrong than the Mac's built-in transcription.")
        case (false, true): Text("Hebrew is now transcribed with the ivrit.ai model.")
        case (false, false): Text("The Mac's built-in transcription gets about 4 in 10 Hebrew words wrong. A model tuned by ivrit.ai gets about 1 in 6 wrong, and runs on this Mac.")
        }
    }
    private var closeTitle: LocalizedStringKey {
        if case .running = model.download { "Continue in the background" } else { "Use the built-in one for now" }
    }
}
