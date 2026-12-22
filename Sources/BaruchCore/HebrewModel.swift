import CryptoKit
import Foundation

/// The optional Whisper model tuned for Hebrew by ivrit.ai.
public enum HebrewModel {
    static var fileURL: URL { Engines.files.modelFolder.appending(path: "ggml-ivrit-turbo.bin") }
    // Pinned so the file cannot change under us.
    private static let source = URL(string: "https://huggingface.co/ivrit-ai/whisper-large-v3-turbo-ggml/resolve/2130c78e4a9cb4914cc4df91a1c3031407789705/ggml-model.bin")!
    private static let sha256 = "c8090411113357097bfafc2b8e228ec1639fa7f5fe4ecb5d054ac0ccef8641b1"

    static var serverBinary: String? {
        (Engines.files.whisperServer.map { [$0.path] } ?? ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"])
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    public static var isDownloaded: Bool { FileManager.default.fileExists(atPath: fileURL.path) }
    public static var hasWhisper: Bool { serverBinary != nil }
    public static var isReady: Bool { isDownloaded && hasWhisper }

    public static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        let delegate = ProgressDelegate(progress)
        let (temporary, response) = try await URLSession.shared.download(from: source, delegate: delegate)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw TranscriberError(String(localized: "The Hebrew model could not be downloaded."))
        }
        guard try checksum(of: temporary) == sha256 else {
            throw TranscriberError(String(localized: "The downloaded Hebrew model is damaged. Please try again."))
        }
        let fileURL = fileURL
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.moveItem(at: temporary, to: fileURL)
    }

    /// Runs the model once and lets it go. macOS prepares it for the graphics chip on its first start, which takes some ten
    /// seconds and would otherwise hold up the first call.
    public static func warmUp() async {
        guard isReady else { return }
        try? await WhisperServer.start(language: "he", model: fileURL).stop()
    }

    private static func checksum(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 8 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in
            report(progress.fractionCompleted)
        }
    }
}
