import Foundation

/// Starts the server the first time it's needed.
final class LazyWhisper: @unchecked Sendable {
    private let language: String
    private let model: URL
    private let lock = NSLock()
    private var starting: Task<WhisperServer, any Error>?
    private var stopped = false

    init(language: String, model: URL) { (self.language, self.model) = (language, model) }

    func server() async throws -> WhisperServer {
        let task = try lock.withLock {
            guard !stopped else { throw TranscriberError(String(localized: "Whisper has stopped.")) }
            if let starting { return starting }
            let task = Task { [language, model] in try await WhisperServer.start(language: language, model: model) }
            starting = task
            return task
        }
        return try await task.value
    }

    func stop() {
        let task = lock.withLock { stopped = true; return starting }
        task?.cancel()  // It may still be waiting for the server.
        Task { (try? await task?.value)?.stop() }
    }
}

/// Runs whisper.cpp's server on this Mac so the model loads once per call. Listens on localhost only.
final class WhisperServer: @unchecked Sendable {
    private let process: Process
    private let lifeline: Pipe
    private let endpoint: URL

    static func start(language: String, model: URL) async throws -> WhisperServer {
        guard let binary = Engines.serverBinary else { throw TranscriberError(String(localized: "Whisper is not installed.")) }
        let server = try WhisperServer(binary: binary, model: model, language: language, port: freePort())
        do { try await server.waitUntilReady() } catch { server.stop(); throw error }
        return server
    }

    private init(binary: String, model: URL, language: String, port: UInt16) throws {
        endpoint = URL(string: "http://127.0.0.1:\(port)")!
        process = Process()
        lifeline = Pipe()
        // The shell ends the server when our end of the pipe closes, even if the app crashes, and ends itself when the
        // server does, which is how `waitUntilReady` notices.
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec 3<&0; \"$@\" 3<&- & server=$!; { read _ <&3; kill $server; } & wait $server; kill $!", "sh",
                             binary, "-m", model.path, "-l", language,
                             "--host", "127.0.0.1", "--port", String(port), "-sns"]
        // Another program the host starts must not keep the pipe open.
        _ = fcntl(lifeline.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.standardInput = lifeline
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func stop() { try? lifeline.fileHandleForWriting.close() }

    /// Transcribes 16 kHz mono samples. `speech` is how sure `SpeechCheck` was that anyone spoke. Gives an empty text
    /// when Whisper seems to have made it up.
    func transcribe(_ samples: [Float], speech: Double) async throws -> String {
        let seconds = Double(samples.count) / Double(ClipCutter.rate)
        // Whisper always listens to 30 seconds, mostly silence after a short clip. Listening only to the clip and a few
        // seconds more is over twice as fast and just as accurate.
        let window = min(Self.wholeWindow, max(500, Int((seconds + 4) * 50)))
        var heard = try await listen(to: samples, window: window)
        if window < Self.wholeWindow, heard.sureness < -0.4 || Double(heard.text.count) > seconds * 30 + 20 {
            heard = try await listen(to: samples, window: Self.wholeWindow)  // Rare: it was unsure or repeated itself.
        }
        // Real speech, even noisy, stays above -0.2. Invented phrases are mostly below -0.4.
        guard heard.sureness >= -0.4 || speech >= 0.9 else { return "" }
        let text = Self.withoutLoops(heard.text.filter { !Self.directionMarks.contains($0) }).trimmingCharacters(in: .whitespaces)
        return Self.isMadeUp(text) ? "" : text
    }

    /// Whisper sometimes gets stuck saying one word over and over. Keeps two of it.
    static func withoutLoops(_ text: String) -> String {
        var kept: [Substring] = []
        var run = 0
        for word in text.split(separator: " ") {
            run = word == kept.last ? run + 1 : 1
            if run <= 2 { kept.append(word) }
        }
        return kept.joined(separator: " ")
    }

    /// Whisper puts these at the start of some lines, which upsets how they show.
    private static let directionMarks: Set<Character> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
                                                          "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"]

    /// What Whisper says by itself when it hears only noise or the other side's voice from the speakers: it learned
    /// from subtitled videos, which end with thanks (and, in Hindi, with asking to subscribe). In an hour-long call it heard "thank you very much" 51 times
    /// that nobody said. Someone really saying only this loses little.
    static func isMadeUp(_ text: String) -> Bool {
        let words = text.filter { $0.isLetter || $0.isWhitespace }.split(separator: " ").joined(separator: " ")
        return madeUp.contains(words)
    }

    private static let madeUp: Set<String> = [
        "תודה רבה", "תודה רבה לכם", "תודה רבה לך", "תודה שצפיתם", "תודה על הצפייה", "תודה רבה על הצפייה",
        "תודה רבה שצפיתם", "תרגום ותזמון", "כתוביות", "Thank you", "Thank you very much", "Thanks for watching",
        "धन्यवाद", "बहुत बहुत धन्यवाद", "देखने के लिए धन्यवाद", "सब्सक्राइब करें", "चैनल को सब्सक्राइब करें",
    ]

    /// 30 seconds, in Whisper's steps of 20 ms.
    private static let wholeWindow = 1500

    private func listen(to samples: [Float], window: Int) async throws -> (text: String, sureness: Double) {
        let boundary = UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("response_format", "verbose_json")
        field("no_language_probabilities", "true")  // would listen to the clip a second time
        field("token_timestamps", "false")
        field("temperature", "0")
        field("beam_size", "5")  // what whisper-cli uses
        field("audio_ctx", String(window))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(Self.wav(samples))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint.appending(path: "inference"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw TranscriberError(String(localized: "Whisper could not transcribe a clip."))
        }
        struct Reply: Decodable {
            struct Segment: Decodable { let text: String; let avg_logprob: Double }
            let segments: [Segment]
        }
        let segments = try JSONDecoder().decode(Reply.self, from: data).segments
        let length = segments.reduce(0) { $0 + $1.text.count }
        let sureness = segments.reduce(0) { $0 + $1.avg_logprob * Double($1.text.count) } / Double(max(length, 1))
        // A segment starts with its own space, unless the server wrapped the line inside a word.
        return (segments.map(\.text).joined().filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces), sureness)
    }

    private func waitUntilReady() async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while process.isRunning, ContinuousClock.now < deadline {
            if let (_, response) = try? await URLSession.shared.data(from: endpoint),
               (response as? HTTPURLResponse)?.statusCode == 200 { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw TranscriberError(String(localized: "Whisper did not start."))
    }

    private static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TranscriberError(String(localized: "No free port for Whisper.")) }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ok else { throw TranscriberError(String(localized: "No free port for Whisper.")) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); put(36 + bytes); data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(16_000)); put(UInt32(32_000)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8)); put(bytes)
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_767)) }
        return data
    }
}
