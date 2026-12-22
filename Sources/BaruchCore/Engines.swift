import Foundation
import Synchronization

/// Where the optional Hebrew engine's files are. A host sets this once, before any call.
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

    /// `modelFolder` keeps the Hebrew model. With a `whisperServer`, only that one is used, never one the user installed.
    public static func configure(modelFolder: URL, whisperServer: URL?) {
        files = Files(modelFolder: modelFolder, whisperServer: whisperServer)
    }
}
