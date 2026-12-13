import XCTest
@testable import Seal_Note

final class StorageLocationTests: XCTestCase {
    func testSelectionIsExplicitAndMutuallyExclusive() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("icloud", forKey: "SNPinnedStorageRoot")
        XCTAssertNil(StorageLocation.load(from: defaults))
        let remote = StorageLocation.drive(account: "account", directory: "id", name: "Folder")
        try remote.save(to: defaults)
        XCTAssertEqual(StorageLocation.load(from: defaults), remote)
        let folder = StorageLocation.folder(Data([1]))
        try folder.save(to: defaults)
        XCTAssertEqual(StorageLocation.load(from: defaults), folder)
    }

    @MainActor
    func testFolderReopensAfterWritingTrashAndKeepsIdentitySeparate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = FolderStorage(containerURL: root)
        try await storage.initializeVault()
        var index = NoteIndex()
        var entry = NoteIndexEntry(noteId: "one", fileName: "one.md", mode: .plain, location: .trash)
        entry.deletedAt = Date()
        index.upsert(entry)
        try storage.saveIndex(index)
        try StorageLocation.validateFolder(root)
        XCTAssertEqual(try storage.loadIndex()?.entries.first?.noteId, "one")
        let drive = GoogleDriveSyncStore.shared
        let first = drive.storage(for: .drive(account: "user", directory: "A", name: "Notes"))
        let second = drive.storage(for: .drive(account: "user", directory: "B", name: "Notes"))
        XCTAssertNotEqual(first.containerURL, second.containerURL)
    }

    func testEmptyAndExistingFoldersAreAcceptedButUnrelatedDataIsUntouched() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let index = root.appendingPathComponent("notes.json")
        try StorageLocation.validateFolder(root)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
        let other = root.appendingPathComponent("unrelated.txt")
        try Data([1]).write(to: other)
        XCTAssertThrowsError(try StorageLocation.validateFolder(root))
        try fm.removeItem(at: other)
        let storage = FolderStorage(containerURL: root)
        try await storage.initializeVault()
        try StorageLocation.validateFolder(root)
        try Data("invalid".utf8).write(to: index)
        XCTAssertThrowsError(try StorageLocation.validateFolder(root))
    }
}
