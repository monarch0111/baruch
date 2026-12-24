import Foundation
import Testing
@testable import BaruchCore

@Suite(.serialized) struct EnginesTests {
    private let folder = URL.temporaryDirectory.appending(path: "engines test \(UUID().uuidString)")

    private func program(_ name: String, _ script: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func defaultsAreBaruchsFolderAndHomebrew() {
        #expect(HebrewModel.fileURL == URL.applicationSupportDirectory.appending(path: "Baruch/ggml-ivrit-turbo.bin"))
        #expect(HebrewModel.serverBinary.map { ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"].contains($0) } ?? true)
    }

    @Test func aHindiModelPutInPlaceByHandIsUsed() throws {
        defer { Engines.files = .init(); try? FileManager.default.removeItem(at: folder) }
        let server = try program("whisper-server", "exit 0")
        Engines.configure(modelFolder: folder, whisperServer: server)
        #expect(WhisperModel.hindi.fileURL == folder.appending(path: "ggml-hindi.bin"))
        #expect(!WhisperModel.hindi.canDownload)  // until one is chosen and pinned
        #expect(!WhisperModel.hindi.isReady)
        try Data().write(to: WhisperModel.hindi.fileURL)
        #expect(WhisperModel.hindi.isReady)
        #expect(!WhisperModel.hebrew.isReady)
        #expect(WhisperModel.for(.hindi)?.code == "hi" && WhisperModel.for(.english) == nil)
    }

    @Test func aHostsFolderAndServerAreTheOnlyOnesUsed() throws {
        defer { Engines.files = .init(); try? FileManager.default.removeItem(at: folder) }
        let server = try program("whisper-server", "exit 0")
        Engines.configure(modelFolder: folder, whisperServer: server)
        #expect(HebrewModel.serverBinary == server.path)
        #expect(!HebrewModel.isReady)
        try Data().write(to: folder.appending(path: "ggml-ivrit-turbo.bin"))
        #expect(HebrewModel.isReady)

        // Homebrew's must not step in for a host's own that is missing.
        Engines.configure(modelFolder: folder, whisperServer: folder.appending(path: "missing"))
        #expect(!HebrewModel.hasWhisper)
    }

    /// In a folder with spaces, and with another program started meanwhile that takes along every open file.
    @Test func theServerEndsWhenItIsStopped() async throws {
        defer { Engines.files = .init(); try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appending(path: "pid")
        Engines.configure(modelFolder: folder, whisperServer: try program("whisper-server", """
            echo $$ > "${0%/*}/pid"
            while [ "$1" != --port ]; do shift; done
            cd "${0%/*}" && exec /usr/bin/python3 -m http.server --bind 127.0.0.1 "$2"
            """))
        let server = try await WhisperServer.start(language: "he", model: HebrewModel.fileURL)
        let pid = try #require(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .newlines)))

        var other = pid_t()
        var arguments = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) }; kill(other, SIGKILL); waitpid(other, nil, 0) }
        #expect(posix_spawn(&other, "/bin/sleep", nil, nil, &arguments, nil) == 0)

        #expect(kill(pid, 0) == 0)
        server.stop()
        for _ in 0..<50 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(kill(pid, 0) != 0)
    }

    @Test func readsWhileAnotherThreadSets() async {
        defer { Engines.files = .init() }
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<200 {
                group.addTask {
                    if i.isMultiple(of: 2) { Engines.configure(modelFolder: URL(filePath: "/a"), whisperServer: URL(filePath: "/a/server")) }
                    // Never one host's folder with another's server.
                    let files = Engines.files
                    #expect((files.modelFolder.path == "/a") == (files.whisperServer != nil))
                }
            }
        }
    }

    @Test func aServerThatExitsAtOnceIsReportedAtOnce() async throws {
        defer { Engines.files = .init(); try? FileManager.default.removeItem(at: folder) }
        Engines.configure(modelFolder: folder, whisperServer: try program("whisper-server", "exit 1"))
        let start = ContinuousClock.now
        await #expect(throws: TranscriberError.self) { _ = try await WhisperServer.start(language: "he", model: HebrewModel.fileURL) }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func givingUpEndsAServerThatIsStillStarting() async throws {
        defer { Engines.files = .init(); try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appending(path: "pid")
        Engines.configure(modelFolder: folder, whisperServer: try program("whisper-server", #"echo $$ > "${0%/*}/pid"; exec sleep 50"#))
        try Data().write(to: HebrewModel.fileURL)
        let engine = Task { try await TranscriptionEngine(choice: .hebrew) }
        var pid: pid_t?
        for _ in 0..<100 where pid == nil {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .newlines)) }
        }
        let server = try #require(pid), start = ContinuousClock.now
        engine.cancel()
        await #expect(throws: (any Error).self) { _ = try await engine.value }
        for _ in 0..<50 where kill(server, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(kill(server, 0) != 0)
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
