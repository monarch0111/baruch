import BaruchNotes
import Foundation
import Observation

/// Every saved call, one file each, plus the writing of final notes. Files stay until the user deletes the call.
@MainActor @Observable
final class CallLibrary {
    /// Newest first.
    private(set) var calls: [SavedCall] = []
    /// Calls whose final notes are being written now.
    private(set) var writing: Set<SavedCall.ID> = []
    /// Why the last attempt at final notes failed.
    private(set) var failures: [SavedCall.ID: ClaudeError] = [:]
    /// Saving or reading went wrong. Cleared by the next save that works.
    private(set) var problem: String?

    /// Nil keeps calls in memory only, which is what test runs of the app do.
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored let findClaude: @Sendable () async throws -> ClaudeCLI

    static let defaultFolder = URL.applicationSupportDirectory.appending(path: "Baruch/Calls")

    init(folder: URL?, findClaude: @escaping @Sendable () async throws -> ClaudeCLI = {
        let defaults = UserDefaults.standard
        let provider = defaults.string(forKey: "provider").flatMap(ClaudeCLI.Provider.init)
            ?? (defaults.bool(forKey: "useCodex") ? .codex : .claude)
        return try await ClaudeCLI.find(provider: provider)
    }) {
        (self.folder, self.findClaude) = (folder, findClaude)
    }

    func call(_ id: SavedCall.ID?) -> SavedCall? { calls.first { $0.id == id } }

    // MARK: Files

    /// Reads the saved calls, away from the main thread. Files that can't be read are left alone.
    func load() async {
        guard let folder else { return }
        let (loaded, unreadable) = await Task.detached { Self.read(folder) }.value
        let known = Set(calls.map(\.id))  // A call may have begun in the meantime.
        calls = (calls + loaded.filter { !known.contains($0.id) }).sorted { $0.began > $1.began }
        if unreadable > 0 {
            problem = "\(unreadable) saved \(unreadable == 1 ? "call" : "calls") couldn't be read. Nothing was deleted: the files are in \(folder.path)."
        }
    }

    nonisolated private static func read(_ folder: URL) -> (calls: [SavedCall], unreadable: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let saved = files.filter { $0.pathExtension == "json" }
        let calls = saved.compactMap { file in (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedCall.self, from: $0) } }
        return (calls, saved.count - calls.count)
    }

    /// Adds the call or replaces its earlier version, and writes it before returning, so it also works while quitting.
    func save(_ call: SavedCall) {
        if let index = calls.firstIndex(where: { $0.id == call.id }) {
            calls[index] = call
        } else {
            calls.insert(call, at: calls.firstIndex { $0.began <= call.began } ?? calls.endIndex)
        }
        guard let folder else { return }
        do {
            let file = file(call.id, in: folder)
            // Only this user may read what was said.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(call).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            problem = nil
        } catch {
            problem = "This call couldn't be saved: \(error.localizedDescription)"
        }
    }

    func delete(_ id: SavedCall.ID) {
        if let folder {
            let file = file(id, in: folder)
            do { try FileManager.default.removeItem(at: file) } catch {
                if FileManager.default.fileExists(atPath: file.path) {
                    problem = "The call couldn't be deleted: \(error.localizedDescription)"
                    return
                }
            }
        }
        calls.removeAll { $0.id == id }
        failures[id] = nil
    }

    func rename(_ id: SavedCall.ID, to title: String) {
        guard var call = call(id), call.title != title else { return }
        call.title = title
        save(call)
    }

    private func file(_ id: SavedCall.ID, in folder: URL) -> URL { folder.appending(path: "\(id.uuidString).json") }

    // MARK: Final notes

    /// Writes the final notes for a call that has none: right after it ends, after a failure, or days later.
    /// `live` is the call's own `CallNotes` when it just ended.
    @discardableResult
    func writeNotes(for id: SavedCall.ID, using live: CallNotes? = nil, after prepare: () async -> Void = {}) async -> CallSummary? {
        guard call(id)?.final == nil, !writing.contains(id) else { return nil }
        writing.insert(id)
        failures[id] = nil
        defer { writing.remove(id) }
        await prepare()
        guard let call = call(id) else { return nil }
        do {
            let notes: CallNotes
            if let live { notes = live } else {
                var configuration = call.notesConfiguration
                configuration.answersAutomatically = false  // The questions in it were asked long ago.
                notes = CallNotes(assistant: try await findClaude(), configuration: configuration)
                call.linesForNotes.forEach(notes.add)
            }
            let summary = try await notes.finish()
            // It may have been renamed or deleted in the meantime.
            guard var latest = self.call(id) else { return nil }
            latest.final = .init(summary)
            // Only over the name Baruch gave it, not one the user typed.
            if let title = summary.title, latest.title == SavedCall.title(app: latest.appName, participants: latest.participants) { latest.title = title }
            save(latest)
            return summary
        } catch {
            if self.call(id) != nil { failures[id] = error as? ClaudeError ?? .failed(error.localizedDescription) }
            return nil
        }
    }
}
