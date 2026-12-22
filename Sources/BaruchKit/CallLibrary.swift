import BaruchNotes
import Foundation
import Observation

/// Every saved call, plus the writing of final notes. Calls stay until the user deletes the call.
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

    /// Called when final notes are written, right after a call or days later.
    @ObservationIgnored var onNotes: (SavedCall) -> Void = { _ in }

    /// Called when they couldn't be written.
    @ObservationIgnored var onFailure: (SavedCall.ID, ClaudeError) -> Void = { _, _ in }

    /// Nil keeps calls in memory only, which is what test runs of the app do.
    @ObservationIgnored private let store: (any CallStore)?
    /// The final notes on their way, to stop them when their call is deleted.
    @ObservationIgnored private var runs: [SavedCall.ID: Task<CallSummary, any Error>] = [:]
    @ObservationIgnored let findAssistant: @Sendable () async throws -> any Assistant

    init(store: (any CallStore)?, findAssistant: @escaping @Sendable () async throws -> any Assistant) {
        (self.store, self.findAssistant) = (store, findAssistant)
    }

    func call(_ id: SavedCall.ID?) -> SavedCall? { calls.first { $0.id == id } }

    // MARK: Saving

    /// Reads the saved calls, away from the main thread.
    func load() async {
        guard let store else { return }
        let loaded = await store.load()
        let known = Set(calls.map(\.id))  // A call may have begun in the meantime.
        calls = (calls + loaded.calls.filter { !known.contains($0.id) }).sorted { $0.began > $1.began }
        if let unreadable = loaded.problem { problem = unreadable }
    }

    /// Adds the call or replaces its earlier version, and writes it before returning, so it also works while quitting.
    func save(_ call: SavedCall) {
        if let index = calls.firstIndex(where: { $0.id == call.id }) {
            calls[index] = call
        } else {
            calls.insert(call, at: calls.firstIndex { $0.began <= call.began } ?? calls.endIndex)
        }
        guard let store else { return }
        do {
            try store.save(call)
            problem = nil
        } catch {
            problem = String(localized: "This call couldn't be saved: \(error.localizedDescription)")
        }
    }

    /// One that fails doesn't keep the others. Which are still there, and why the first of them is.
    @discardableResult
    func delete(_ ids: Set<SavedCall.ID>) -> (kept: Set<SavedCall.ID>, why: String?) {
        var kept: Set<SavedCall.ID> = [], why: String?
        for id in ids {
            do { try store?.delete(id) } catch {
                kept.insert(id)
                why = why ?? error.localizedDescription
                continue
            }
            calls.removeAll { $0.id == id }
            failures[id] = nil
            runs[id]?.cancel()
        }
        return (kept, why)
    }

    func rename(_ id: SavedCall.ID, to title: String) {
        guard var call = call(id), call.title != title else { return }
        call.title = title
        save(call)
    }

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
                notes = CallNotes(assistant: try await findAssistant(), configuration: configuration)
                call.linesForNotes.forEach { notes.add($0) }
            }
            guard self.call(id) != nil else { return nil }
            let run = Task { try await notes.finish() }
            runs[id] = run
            defer { runs[id] = nil }
            let summary = try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
            // It may have been renamed or deleted in the meantime.
            guard var latest = self.call(id) else { return nil }
            latest.final = .init(summary)
            // Only over the name Baruch gave it, not one the user typed.
            if let title = summary.title, latest.title == latest.firstTitle { latest.title = title }
            save(latest)
            onNotes(latest)
            return summary
        } catch {
            if self.call(id) != nil {
                let failure = error as? ClaudeError ?? .failed(error.localizedDescription)
                failures[id] = failure
                onFailure(id, failure)
            }
            return nil
        }
    }
}
