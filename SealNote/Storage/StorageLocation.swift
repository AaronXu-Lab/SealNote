import Foundation

/// One atomic preference. A cache URL is never a selectable location.
nonisolated enum StorageLocation: Codable, Equatable {
    case folder(Data)
    case drive(account: String, directory: String, name: String)

    static let key = "SealNote.storageLocation.v1"
    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? Foundation.JSONDecoder().decode(Self.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try Foundation.JSONEncoder().encode(self), forKey: Self.key)
    }

    static func bookmark(_ url: URL) throws -> Self {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = .withSecurityScope
        #else
        let options: URL.BookmarkCreationOptions = .minimalBookmark
        #endif
        return .folder(try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil))
    }

    func openFolder() throws -> FolderStorage {
        guard case .folder(let data) = self else { throw StorageError.locationUnavailable }
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        let storage = FolderStorage(containerURL: url, scoped: true)
        try Self.validateFolder(url)
        if stale { try Self.bookmark(url).save() }
        return storage
    }

    static func validateFolder(_ url: URL) throws {
        let fm = FileManager.default
        guard url.isFileURL, fm.isWritableFile(atPath: url.path) else { throw StorageError.locationUnavailable }
        let files = try fm.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }
        if files.isEmpty { return }
        guard files.contains("notes.json") else { throw FolderError.unrecognized }
        let decoder = Foundation.JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let index = try decoder.decode(NoteIndex.self, from: Data(contentsOf: url.appendingPathComponent("notes.json")))
        guard index.version == 1, index.type == "note_index",
              index.entries.allSatisfy({ safeComponent($0.fileName) && safeComponent($0.noteId) }),
              !files.contains(where: { (try? fm.destinationOfSymbolicLink(atPath: url.appendingPathComponent($0).path)) != nil })
        else { throw FolderError.unrecognized }
    }

    static func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }

    enum FolderError: LocalizedError {
        case unrecognized
        var errorDescription: String? { "请选择空文件夹或已有的 Seal Note 文件夹。也可以新建一个子文件夹。" }
    }
}
