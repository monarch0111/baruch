import CryptoKit
import Foundation

/// An optional Whisper model for one language, run by whisper.cpp's server on this Mac.
public struct WhisperModel: Sendable {
    /// The language as `CallLanguage` says it.
    public let language: CallLanguage
    /// What Whisper is told the language is.
    let code: String
    /// Who tuned it, as `TranscriptionEngine.name` shows it.
    let maker: String
    let fileName: String
    /// Pinned so the file cannot change under us. Nil while no model is chosen to download: a file put in the model
    /// folder by hand under `fileName` is still used.
    private let source: URL?
    private let sha256: String?
    /// About how big the download is, in GB, for the setup window.
    public let gigabytes: Double

    /// The Whisper model tuned for Hebrew by ivrit.ai.
    public static let hebrew = WhisperModel(
        language: .hebrew, code: "he", maker: "ivrit.ai", fileName: "ggml-ivrit-turbo.bin",
        source: URL(string: "https://huggingface.co/ivrit-ai/whisper-large-v3-turbo-ggml/resolve/2130c78e4a9cb4914cc4df91a1c3031407789705/ggml-model.bin")!,
        sha256: "c8090411113357097bfafc2b8e228ec1639fa7f5fe4ecb5d054ac0ccef8641b1", gigabytes: 1.6)

    /// A Whisper model tuned for Hindi. None is pinned for download yet: candidates are compared first on the same
    /// Hindi recordings (see README, Languages). Until then, a ggml file put at `fileURL` is used.
    public static let hindi = WhisperModel(
        language: .hindi, code: "hi", maker: "Hindi", fileName: "ggml-hindi.bin", source: nil, sha256: nil, gigabytes: 1.5)

    public static let all = [hebrew, hindi]

    public static func `for`(_ language: CallLanguage) -> WhisperModel? { all.first { $0.language == language } }

    public var fileURL: URL { Engines.files.modelFolder.appending(path: fileName) }

    public var isDownloaded: Bool { FileManager.default.fileExists(atPath: fileURL.path) }
    /// Whether Baruch can download it, rather than the user putting it in place.
    public var canDownload: Bool { source != nil && sha256 != nil }
    public static var hasWhisper: Bool { Engines.serverBinary != nil }
    public var isReady: Bool { isDownloaded && Self.hasWhisper }

    public func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let source, let sha256 else {
            throw TranscriberError(String(localized: "This model can't be downloaded yet."))
        }
        let delegate = ProgressDelegate(progress)
        let (temporary, response) = try await URLSession.shared.download(from: source, delegate: delegate)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw TranscriberError(String(localized: "The model could not be downloaded."))
        }
        guard try Self.checksum(of: temporary) == sha256 else {
            throw TranscriberError(String(localized: "The downloaded model is damaged. Please try again."))
        }
        let fileURL = fileURL
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.moveItem(at: temporary, to: fileURL)
    }

    /// Runs the model once and lets it go. macOS prepares it for the graphics chip on its first start, which takes some ten
    /// seconds and would otherwise hold up the first call.
    public func warmUp() async {
        guard isReady else { return }
        try? await WhisperServer.start(language: code, model: fileURL).stop()
    }

    private static func checksum(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 8 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The optional Whisper model tuned for Hebrew by ivrit.ai. Kept for hosts that call it by this name.
public enum HebrewModel {
    static var fileURL: URL { WhisperModel.hebrew.fileURL }
    static var serverBinary: String? { Engines.serverBinary }
    public static var isDownloaded: Bool { WhisperModel.hebrew.isDownloaded }
    public static var hasWhisper: Bool { WhisperModel.hasWhisper }
    public static var isReady: Bool { WhisperModel.hebrew.isReady }
    public static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await WhisperModel.hebrew.download(progress: progress)
    }
    public static func warmUp() async { await WhisperModel.hebrew.warmUp() }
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
