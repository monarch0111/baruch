import Foundation

/// Where saved calls are kept. `CallLibrary` holds them in memory and asks the store for the rest.
public protocol CallStore: Sendable {
    /// Every saved call, in any order, and what to tell the user if some couldn't be read. Leave those alone, never delete them.
    /// Runs away from the main thread.
    func load() async -> (calls: [SavedCall], problem: String?)
    /// Adds the call or replaces its earlier version. Runs on the main thread every two seconds of a call, and must be done
    /// when it returns, so it also works while quitting.
    func save(_ call: SavedCall) throws
    /// Moves the call to the Trash: that is what the user was told. Deleting a call that isn't there is not an error.
    func delete(_ id: SavedCall.ID) throws
}

/// One JSON file for each call, readable by this user only.
public struct FolderStore: CallStore {
    public static let defaultFolder = URL.applicationSupportDirectory.appending(path: "Baruch/Calls")
    private let folder: URL
    private let trash: @Sendable (URL) throws -> Void

    /// `trash` is for tests, which must not fill the user's.
    public init(folder: URL = defaultFolder, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        (self.folder, self.trash) = (folder, trash)
    }

    @concurrent public func load() async -> (calls: [SavedCall], problem: String?) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let saved = files.filter { $0.pathExtension == "json" }
        let calls = saved.compactMap { file in (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedCall.self, from: $0) } }
        let problem: String? = switch saved.count - calls.count {
        case 0: nil
        case 1: String(localized: "1 saved call couldn't be read. Nothing was deleted: the files are in \(folder.path).")
        case let unreadable: String(localized: "\(unreadable) saved calls couldn't be read. Nothing was deleted: the files are in \(folder.path).")
        }
        return (calls, problem)
    }

    public func save(_ call: SavedCall) throws {
        let file = file(call.id)
        // Only this user may read what was said.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(call).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public func delete(_ id: SavedCall.ID) throws {
        let file = file(id)
        do { try trash(file) } catch {
            if FileManager.default.fileExists(atPath: file.path) { throw error }
        }
    }

    private func file(_ id: SavedCall.ID) -> URL { folder.appending(path: "\(id.uuidString).json") }
}
