import BaruchCore
import SwiftUI

/// Asked once after installing; can be reopened from the main window.
struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("setupDone") private var setupDone = false
    @State private var progress: Double?
    @State private var error: String?
    @State private var downloaded = HebrewModel.isDownloaded
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Do you have calls in Hebrew?").font(.title2.bold())
            Text("Baruch uses Apple's built-in transcription. For Hebrew, a model tuned by ivrit.ai is much more accurate. It is a 1.6 GB download and runs on this Mac. You can add it later.")
                .fixedSize(horizontal: false, vertical: true)
            if !HebrewModel.hasWhisper {
                Text("It also needs whisper.cpp. Run this in Terminal:").fixedSize(horizontal: false, vertical: true)
                Text("brew install whisper-cpp").font(.body.monospaced()).textSelection(.enabled)
            }
            if let progress { ProgressView(value: progress) { Text("Downloading…") } }
            if downloaded { Label("Hebrew model downloaded", systemImage: "checkmark.circle") }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(downloaded ? "Done" : "Use Apple's for now") {
                    task?.cancel()
                    setupDone = true
                    dismiss()
                }
                .keyboardShortcut(downloaded ? .defaultAction : .cancelAction)
                if !downloaded {
                    Button("Download Hebrew model") { download() }
                        .buttonStyle(.borderedProminent).disabled(progress != nil)
                }
            }
        }
        .padding(20).frame(width: 420)
    }

    private func download() {
        error = nil
        progress = 0
        task = Task {
            do {
                try await HebrewModel.download { value in Task { @MainActor in if progress != nil { progress = value } } }
                downloaded = true
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            progress = nil
        }
    }
}
