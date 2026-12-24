import BaruchNotes
import BaruchUI
import Foundation
import Observation

/// The files the user gave for the next call or the one going on: picked, dropped, or as a path in the notes before a call.
/// Their text is only in memory, and they are gone when the call ends.
@MainActor @Observable
final class FileShelf {
    private struct Item {
        var shown: AttachedFile
        /// Tells whether it is there already.
        let path: String
        var file: CallFile?
        /// Added by a path in the notes.
        var isTyped = false
    }

    private var items: [Item] = []
    /// What the user is told next to the notes about the paths in them.
    private(set) var typed: [TypedFile] = []
    /// Called whenever the files that can be used changed.
    @ObservationIgnored var onChange: ([CallFile]) -> Void = { _ in }

    /// One whose path can't be read is told of next to the path, not here.
    var shown: [AttachedFile] {
        items.filter { item in if item.isTyped, case .failed = item.shown.state { false } else { true } }.map(\.shown)
    }
    var ready: [CallFile] { items.compactMap(\.file) }

    func add(_ urls: [URL]) { for url in urls { add(url, isTyped: false) } }

    private static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    private func add(_ url: URL, isTyped: Bool) {
        let path = Self.path(url)
        if let index = items.firstIndex(where: { $0.path == path }) {
            // Picked again after it failed: perhaps it can be read now.
            guard !isTyped, case .failed = items[index].shown.state else { return }
            items.remove(at: index)
        }
        let shown = AttachedFile(name: url.lastPathComponent, state: .reading), id = shown.id
        items.append(Item(shown: shown, path: path, isTyped: isTyped))
        guard items.count(where: { if case .failed = $0.shown.state { false } else { true } }) <= CallFile.maximumCount else {
            return end(id, .failed(String(localized: "Only \(CallFile.maximumCount) files fit in one call.")))
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { () throws(CallFile.Failure) in try CallFile(id: id, reading: url) } }.value
            switch result {
            case .success(let file):
                let note = file.pagesWithoutText == 0 ? nil : String(localized: "\(file.pagesWithoutText) of \(file.pages ?? 0) pages are pictures and can't be read.")
                end(id, .ready(note: note), file)
            case .failure(let failure): end(id, .failed(Self.words(for: failure)))
            }
        }
    }

    /// Does nothing if it was removed meanwhile.
    private func end(_ id: UUID, _ state: AttachedFile.State, _ file: CallFile? = nil) {
        guard let index = items.firstIndex(where: { $0.shown.id == id }) else { return }
        items[index].shown.state = state
        items[index].file = file
        if items[index].isTyped { showTyped() }
        if file != nil { onChange(ready) }
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.shown.id == id }) else { return }
        let item = items.remove(at: index)
        // Its path may still be in the notes, and must not bring it back.
        removed.insert(item.path)
        showTyped()
        if item.file != nil { onChange(ready) }
    }

    /// For the next call, whose notes the user may have begun during this one.
    func clear(notes: String) {
        setAside(notes)
        (items, typed, mentions, removed) = ([], [], [], [])
        typing?.cancel()
        onChange([])
        look()
    }

    // MARK: Paths in the notes before a call

    /// The notes as they were last looked at.
    @ObservationIgnored private var known = ""
    /// Paths that the app put in the notes, not the user. They are never opened.
    @ObservationIgnored private var foreign: Set<String> = []
    /// Files that the user took away while their path stayed.
    @ObservationIgnored private var removed: Set<String> = []
    @ObservationIgnored private var mentions: [TypedPaths.Mention] = []
    @ObservationIgnored private var typing: Task<Void, Never>?
    @ObservationIgnored var pause = Duration.milliseconds(800)

    /// The user changed the notes. A path is half written for a while, so it waits until they pause, and during a call until
    /// that is over, because the file is for the next one.
    func userTyped(_ new: String, over old: String, isDuringCall: Bool = false) {
        setAside(old)
        known = new
        typing?.cancel()
        if isDuringCall { return foreign.formIntersection(TypedPaths.find(in: new).map(\.raw)) }
        typing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { self?.look() }
        }
    }

    /// When the call starts, without waiting.
    func check(_ notes: String) {
        setAside(notes)
        typing?.cancel()
        look()
    }

    /// Whatever is new since the user last typed came from somewhere else.
    private func setAside(_ notes: String) {
        guard notes != known else { return }
        let own = Set(TypedPaths.find(in: known).map(\.raw))
        foreign.formUnion(Set(TypedPaths.find(in: notes).map(\.raw)).subtracting(own))
        known = notes
    }

    private func look() {
        let all = TypedPaths.find(in: known)
        // Once it is gone from the notes, writing it again is the user's wish.
        foreign.formIntersection(all.map(\.raw))
        removed.formIntersection(all.map { Self.path($0.url) })
        mentions = all.filter { !foreign.contains($0.raw) }
        let paths = Set(mentions.map { Self.path($0.url) })
        items.removeAll { item in if item.isTyped, !paths.contains(item.path), case .failed = item.shown.state { true } else { false } }
        for mention in mentions where !removed.contains(Self.path(mention.url)) { add(mention.url, isTyped: true) }
        showTyped()
    }

    private func showTyped() {
        var seen: Set<String> = []
        typed = mentions.compactMap { mention in
            let path = Self.path(mention.url)
            guard seen.insert(path).inserted, let item = items.first(where: { $0.path == path }) else { return nil }
            switch item.shown.state {
            case .reading: return nil
            case .ready: return TypedFile(name: item.shown.name)
            case .failed(let why): return TypedFile(name: item.shown.name, problem: why)
            }
        }
    }

    private static func words(for failure: CallFile.Failure) -> String {
        switch failure {
        case .missing: String(localized: "There is no such file.")
        case .unreadable: String(localized: "This file can't be opened.")
        case .folder: String(localized: "This is a folder. Only files can be added.")
        case .unsupported: String(localized: "Only PDF, Word (.docx), RTF, Markdown and text files can be read.")
        case .tooBig: String(localized: "This file is too long. The limit is 50 MB, or about 700 full pages of text.")
        case .noText: String(localized: "There is no text in this file.")
        case .scanned: String(localized: "This PDF is a scan: pictures of pages, without text to read.")
        case .locked: String(localized: "This PDF needs a password.")
        case .keys: String(localized: "\(productName) doesn't read files in places that hold keys and passwords.")
        }
    }
}
