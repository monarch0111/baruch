import Foundation
import Synchronization

/// Where the optional Whisper engine's files are. A host sets this once, before any call.
public enum Engines {
    struct Files: Sendable {
        var modelFolder = URL.applicationSupportDirectory.appending(path: "Baruch")
        /// Nil for Homebrew's.
        var whisperServer: URL?
    }

    private static let current = Mutex(Files())
    static var files: Files {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    /// The `whisper-server` to run: the host's, or else Homebrew's.
    static var serverBinary: String? {
        (files.whisperServer.map { [$0.path] } ?? ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"])
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// `modelFolder` keeps the Whisper models for Hebrew and Hindi. With a `whisperServer`, only that one is used, never one the user installed.
    public static func configure(modelFolder: URL, whisperServer: URL?) {
        files = Files(modelFolder: modelFolder, whisperServer: whisperServer)
    }
}
