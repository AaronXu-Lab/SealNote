import CryptoKit
import Darwin
import Foundation

nonisolated struct GoogleDriveSnapshot: Codable {
    static let maxBytes = 64 * 1024 * 1024
    let files: [String: Data]

    var isEmptyVault: Bool {
        files.count == 2 && files["notes.json"] != nil && files[".meta/vault.json"] != nil
    }

    /// Independent of property list key ordering and file system metadata.
    var digest: String {
        var hasher = SHA256()
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(SHA256.hash(data: data)))
        }
        return Self.hex(hasher.finalize())
    }

    static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else { throw GoogleDriveError.tooLarge }
        return data
    }

    static func capture(at root: URL) throws -> Self? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw GoogleDriveError.invalidSnapshot }
        let prefix = root.standardizedFileURL.path + "/"
        var files: [String: Data] = [:]
        var bytes = 0
        for case let url as URL in enumerator {
            let path = String(url.standardizedFileURL.path.dropFirst(prefix.count))
            guard allowed(path) else { continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw GoogleDriveError.invalidSnapshot
            }
            guard (values.fileSize ?? 0) <= maxBytes - bytes else { throw GoogleDriveError.tooLarge }
            let data = try Data(contentsOf: url)
            bytes += data.count
            guard bytes <= maxBytes else { throw GoogleDriveError.tooLarge }
            files[path] = data
        }
        if let enumerationError { throw enumerationError }
        guard !files.isEmpty else { return nil }
        // Initialization writes the index before the descriptor. If the app
        // quit between those steps, an empty index can be initialized again.
        if files.count == 1, let data = files["notes.json"],
           try Self.decoder().decode(NoteIndex.self, from: data).entries.isEmpty {
            return nil
        }
        return try Self(files: files).validated()
    }

    func validated() throws -> Self {
        guard files.keys.allSatisfy(Self.allowed),
              Set(files.keys.map(Self.filesystemKey)).count == files.count,
              let indexData = files["notes.json"],
              let descriptorData = files[".meta/vault.json"] else { throw GoogleDriveError.invalidSnapshot }

        let decoder = Self.decoder()
        let index = try decoder.decode(NoteIndex.self, from: indexData)
        let descriptor = try decoder.decode(VaultDescriptor.self, from: descriptorData)
        guard index.version == 1, index.type == "note_index", descriptor.schemaVersion == 1,
              !descriptor.vaultId.isEmpty else { throw GoogleDriveError.invalidSnapshot }
        let filesByPath = Dictionary(uniqueKeysWithValues: files.map { (Self.filesystemKey($0.key), $0.value) })
        for entry in index.entries {
            let path = entry.location == .notes ? entry.fileName : "trash/\(entry.fileName)"
            guard Self.allowed(path), let data = filesByPath[Self.filesystemKey(path)],
                  try MarkdownNoteFile.parse(from: data).noteId == entry.noteId else {
                throw GoogleDriveError.invalidSnapshot
            }
        }
        for (path, data) in files where path.hasSuffix("/manifest.json") {
            let manifest = try decoder.decode(NoteAttachmentManifest.self, from: data)
            let directory = path.split(separator: "/").dropLast().joined(separator: "/")
            guard let noteID = directory.split(separator: "/").last, noteID == manifest.noteId,
                  manifest.attachments.allSatisfy({
                      Self.safeComponent($0.fileName) && filesByPath[Self.filesystemKey("\(directory)/\($0.fileName)")] != nil
                  }) else { throw GoogleDriveError.invalidSnapshot }
        }
        return self
    }

    func install(at root: URL) throws {
        let fm = FileManager.default
        let parent = root.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for (path, data) in files {
            let output = staging.appendingPathComponent(path)
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: output, options: .withoutOverwriting)
        }

        guard fm.fileExists(atPath: root.path) else {
            try fm.moveItem(at: staging, to: root)
            return
        }
        // Exchange directories atomically on the same volume. Existing files
        // stay intact if writing the staging directory fails midway.
        guard renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, root.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func decoder() -> Foundation.JSONDecoder {
        let decoder = Foundation.JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func allowed(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        guard parts.allSatisfy(safeComponent) else { return false }
        if path == ".meta/vault.json" || path == "notes.json" { return true }
        switch parts.count {
        case 1: return path.hasSuffix(".md")
        case 2: return ["trash", "conflicts"].contains(parts[0]) && path.hasSuffix(".md")
        case 3: return parts[0] == "attachments"
        case 4: return parts[0] == "trash" && parts[1] == "attachments"
        default: return false
        }
    }

    private static func safeComponent(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".."
            && !component.contains("/") && !component.contains("\0")
    }

    private static func filesystemKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }
}
