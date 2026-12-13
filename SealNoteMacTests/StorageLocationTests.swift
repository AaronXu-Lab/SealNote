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

final class StorageSelectionTests: XCTestCase {
    @MainActor
    func testCloudRemainsAvailableWhenFolderIsDisabledAndReopened() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = SettingsStore(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let local = root.appendingPathComponent("Local")
        let cloud = root.appendingPathComponent("Cloud")
        for url in [local, cloud] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let vault = VaultStore(settings: settings)
        try await vault.selectLocation(.bookmark(cloud), as: .iCloud)
        try await vault.setEnabled(true, for: .folder)
        XCTAssertEqual(vault.selection.checked, [.iCloud])
        try await vault.selectLocation(.bookmark(local), as: .folder)
        try await vault.setEnabled(false, for: .folder)
        XCTAssertEqual(vault.defaultDestination, .iCloud)
        let restored = VaultStore(settings: settings)
        await restored.initialize()
        XCTAssertEqual(restored.enabledDestinations, [.iCloud])
        try await restored.setEnabled(true, for: .folder)
        XCTAssertEqual(Set(restored.enabledDestinations), [.folder, .iCloud])
    }

    func testDiscoverExistingCloudLibraryAndRespectOptOut() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appendingPathComponent("Mobile Documents/iCloud~com~xuweinan~sealnote/Documents")
        var selection = StorageSelection()
        selection.discoverCloudLibrary(at: docs)
        XCTAssertTrue(selection.checked.isEmpty)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        selection.discoverCloudLibrary(at: docs)
        XCTAssertEqual(selection.checked, [.iCloud])
        selection = StorageSelection()
        let storage = FolderStorage(containerURL: docs)
        try await storage.initializeVault()
        try storage.saveIndex(NoteIndex())
        selection.discoverCloudLibrary(at: docs)
        XCTAssertEqual(selection.checked, [.iCloud])
        selection.setChecked(false, for: .iCloud)
        selection.discoverCloudLibrary(at: docs)
        XCTAssertTrue(selection.checked.isEmpty)
    }

    func testCloudOnlyRestoresWithoutPhantomFolder() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var old = StorageSelection()
        old.checked = [.iCloud, .folder]
        old.locations[.iCloud] = .folder(Data([2]))
        try old.persist(to: defaults)
        var restored = StorageSelection.restore(from: defaults)
        XCTAssertEqual(restored.checked, [.iCloud])
        restored.setChecked(true, for: .folder)
        XCTAssertEqual(restored.checked, [.iCloud])
        restored.locations[.folder] = .folder(Data([1]))
        restored.setChecked(true, for: .folder)
        XCTAssertEqual(restored.checked, [.folder, .iCloud])
        restored.setChecked(false, for: .folder)
        XCTAssertEqual(restored.checked, [.iCloud])
        XCTAssertTrue(restored.canApply)
    }

    func testFolderRequiresSelectionBeforeChecking() {
        var selection = StorageSelection()
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertFalse(selection.canApply)
        selection.locations[.folder] = .folder(Data([1]))
        selection.setChecked(true, for: .folder)
        XCTAssertTrue(selection.canApply)
        selection.setChecked(true, for: .iCloud)
        XCTAssertFalse(selection.canApply)
        selection.locations[.iCloud] = .folder(Data([2]))
        XCTAssertTrue(selection.canApply)
        selection.setChecked(true, for: .googleDrive)
        XCTAssertFalse(selection.canApply)
        selection.locations[.googleDrive] = .drive(account: "a", directory: "b", name: "Notes")
        XCTAssertTrue(selection.canApply)
        selection.setChecked(false, for: .folder)
        selection.setChecked(false, for: .iCloud)
        XCTAssertTrue(selection.canApply)
        selection.setChecked(false, for: .googleDrive)
        XCTAssertFalse(selection.canApply)
    }
}
