import CryptoKit
import Foundation
import XCTest
@testable import Seal_Note

@MainActor
final class EncryptedNoteConversionTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var storage: ConversionTestStorage!
    private var settings: SettingsStore!
    private var store: VaultStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "EncryptedNoteConversionTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        settings = SettingsStore(defaults: defaults)
        storage = try ConversionTestStorage(root: root)
        store = VaultStore(storage: storage, settings: settings)
        store.configureForTesting(vaultId: "conversion-tests")
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
        store = nil
        storage = nil
        settings = nil
        defaults = nil
    }

    func testOverlappingEditorSavesKeepOnlyLatestBody() async throws {
        var note = try await store.createNote(body: "记录", isEncrypted: false)
        // Simulate an editor that has been open for several seconds without sleeping.
        note.updatedAt = note.updatedAt.addingTimeInterval(-5)
        let editor = StickyNoteEditorViewModel(note: note, vaultStore: store)
        let started = expectation(description: "First autosave is writing")
        let resume = DispatchSemaphore(value: 0)
        storage.beforeWrite = { file in
            guard file.body == "记录\n第一段" else { return }
            started.fulfill()
            _ = resume.wait(timeout: .now() + 5)
        }
        editor.textDidChange("记录\n第一段")
        await fulfillment(of: [started], timeout: 3)
        editor.textDidChange("记录\n第一段\n第二段")
        editor.saveImmediately()
        editor.onDisappear()
        resume.signal()
        for _ in 0..<200 {
            if editor.note.body == editor.text { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(editor.note.body, editor.text)
        XCTAssertEqual(store.plainNotes.map(\.body), [editor.text])
        await store.refreshFromStorage()
        XCTAssertEqual(store.plainNotes.map(\.body), [editor.text])
    }

    func testConflictShowsStoredTitleEvenAfterRefresh() async throws {
        let note = try await store.createNote(body: "初稿", isEncrypted: false)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))
        let url = root.appendingPathComponent(entry.fileName)
        let external = MarkdownNoteFile(noteId: note.id, createdAt: note.createdAt,
            updatedAt: note.updatedAt.addingTimeInterval(0.25), title: "外部标题", body: "外部编辑")
        try storage.saveMarkdownFile(external, at: url)
        await store.refreshFromStorage()
        try await store.updateNote(note, body: "本地编辑")
        let copy = try XCTUnwrap(store.plainNotes.first { $0.id != note.id })
        XCTAssertEqual(copy.body, external.body)
        let copyURL = root.appendingPathComponent("\(copy.id).md")
        let title = try XCTUnwrap(storage.loadMarkdownFile(at: copyURL).title)
        XCTAssertTrue(title.hasPrefix("外部标题（冲突副本 "))
        XCTAssertEqual(store.displayTitle(for: copy), title)
        await store.refreshFromStorage()
        XCTAssertEqual(store.displayTitle(for: copy), title)
        XCTAssertEqual(store.plainNotes.count, 2)
    }

    func testRepeatedSaveOfIdenticalDiskBodyCreatesNoCopy() async throws {
        var note = try await store.createNote(body: "初稿", isEncrypted: false)
        note.updatedAt = note.updatedAt.addingTimeInterval(-5)
        try await store.updateNote(note, body: "定稿")
        try await store.updateNote(note, body: "定稿")
        XCTAssertEqual(store.plainNotes.map(\.body), ["定稿"])
    }

    func testFailedConflictWritePreservesOriginal() async throws {
        let note = try await store.createNote(body: "初稿", isEncrypted: false)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))
        let url = root.appendingPathComponent(entry.fileName)
        let external = MarkdownNoteFile(noteId: note.id, createdAt: note.createdAt,
            updatedAt: note.updatedAt.addingTimeInterval(5), title: "外部标题", body: "外部编辑")
        try storage.saveMarkdownFile(external, at: url)
        storage.beforeWrite = { file in
            if file.noteId != note.id { throw StorageError.locationUnavailable }
        }
        do {
            try await store.updateNote(note, body: "本地编辑")
            XCTFail("Expected conflict backup failure")
        } catch StorageError.locationUnavailable {}
        XCTAssertEqual(try storage.loadMarkdownFile(at: url).body, external.body)
    }

    func testUntitledPlainIDFileFallsBackToBody() async throws {
        let note = try await store.createNote(body: "# 正文标题\n内容", isEncrypted: false, generatesTitle: false)
        var index = try XCTUnwrap(storage.loadIndex())
        let entry = try XCTUnwrap(index.entry(for: note.id))
        let url = root.appendingPathComponent("\(note.id).md")
        try FileManager.default.moveItem(at: root.appendingPathComponent(entry.fileName), to: url)
        index.upsert(NoteIndexEntry(noteId: note.id, fileName: url.lastPathComponent, mode: .plain, location: .notes))
        try storage.saveIndex(index)
        await store.refreshFromStorage()
        XCTAssertFalse(store.hasStableTitle(for: note))
        XCTAssertEqual(store.displayTitle(for: note), "正文标题")
    }

    func testEncryptedIDFileUsesSavedTitleOrSafeFallback() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let note = try await store.createNote(body: "# 原标题\n正文", isEncrypted: true)
        var index = try XCTUnwrap(storage.loadIndex())
        let entry = try XCTUnwrap(index.entry(for: note.id))
        let url = root.appendingPathComponent("\(note.id).md")
        try FileManager.default.moveItem(at: root.appendingPathComponent(entry.fileName), to: url)
        index.upsert(NoteIndexEntry(noteId: note.id, fileName: url.lastPathComponent, mode: .encrypted, location: .notes))
        try storage.saveIndex(index)
        let reader = VaultStore(storage: storage, settings: SettingsStore(defaults: defaults))
        reader.configureForTesting(vaultId: "conversion-tests")
        await reader.refreshFromStorage()
        XCTAssertEqual(reader.lockedEncryptedNotes.first?.title, "原标题")
        XCTAssertEqual(reader.displayTitle(for: note), "原标题")
        let file = try storage.loadMarkdownFile(at: url)
        try storage.saveMarkdownFile(MarkdownNoteFile(noteId: note.id, createdAt: file.createdAt,
            updatedAt: file.updatedAt, title: nil, body: file.body), at: url)
        await reader.refreshFromStorage()
        XCTAssertEqual(reader.lockedEncryptedNotes.first?.title, "加密笔记")
        XCTAssertFalse(reader.hasStableTitle(for: note))
        XCTAssertEqual(reader.displayTitle(for: note), "原标题")
    }

    func testMissingFileConvertsAvailableNotesKeepsKeyAndCanRetry() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let available = try await store.createNote(body: "Available secret", isEncrypted: true)
        let missing = try await store.createNote(body: "Missing secret", isEncrypted: true)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: missing.id))
        let missingURL = root.appendingPathComponent(entry.fileName)
        let savedData = try Data(contentsOf: missingURL)
        try FileManager.default.removeItem(at: missingURL)

        do {
            _ = try await store.decryptAllEncryptedNotesAndRemoveKey()
            XCTFail("Must retain the key for an unavailable note")
        } catch {
            XCTAssertEqual(error as? EncryptedNoteConversionError, .filesUnavailable(remaining: 1, converted: 1))
        }
        XCTAssertNotNil(settings.vaultKeyFileReference)
        XCTAssertEqual(store.encryptedEntryCount, 1)
        XCTAssertEqual(try storage.loadIndex()?.entry(for: available.id)?.mode, .plain)
        XCTAssertEqual(try storage.loadIndex()?.entry(for: missing.id), entry)
        XCTAssertTrue(store.plainNotes.contains { $0.id == available.id && $0.body == "Available secret" })

        try savedData.write(to: missingURL)
        let converted = try await store.decryptAllEncryptedNotesAndRemoveKey()
        XCTAssertEqual(converted, 1)
        XCTAssertNil(settings.vaultKeyFileReference)
        XCTAssertEqual(store.encryptedEntryCount, 0)
        XCTAssertEqual(store.plainNotes.count, 2)
    }

    func testRenamedEncryptedFileIsLocatedByNoteID() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let note = try await store.createNote(body: "Renamed secret", isEncrypted: true)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))
        let renamedURL = root.appendingPathComponent("renamed-on-another-device.md")
        try FileManager.default.moveItem(at: root.appendingPathComponent(entry.fileName), to: renamedURL)

        let count = try await store.decryptAllEncryptedNotesAndRemoveKey()
        XCTAssertEqual(count, 1)
        XCTAssertNil(settings.vaultKeyFileReference)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertEqual(store.plainNotes.first?.body, "Renamed secret")
    }

    func testTrashNotesAreConvertedAndRemainInTrash() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let note = try await store.createNote(body: "Trash secret", isEncrypted: true)
        try await store.deleteNote(note)
        let original = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))

        let count = try await store.decryptAllEncryptedNotesAndRemoveKey()
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))
        XCTAssertEqual(count, 1)
        XCTAssertEqual(entry.location, .trash)
        XCTAssertEqual(entry.deletedAt, original.deletedAt)
        XCTAssertEqual(entry.purgeAfter, original.purgeAfter)
        XCTAssertEqual(entry.mode, .plain)
        let file = try storage.loadMarkdownFile(at: root.appendingPathComponent("trash").appendingPathComponent(entry.fileName))
        XCTAssertEqual(file.body, "Trash secret")
        XCTAssertNil(settings.vaultKeyFileReference)
    }

    func testDownloadPendingKeepsKeyAndEncryptedIndex() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let note = try await store.createNote(body: "Cloud secret", isEncrypted: true)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: note.id))
        storage.pendingURL = root.appendingPathComponent(entry.fileName)
        do {
            _ = try await store.decryptAllEncryptedNotesAndRemoveKey()
            XCTFail("A download must finish before removing the key")
        } catch {
            XCTAssertEqual(error as? EncryptedNoteConversionError, .filesUnavailable(remaining: 1, converted: 0))
        }
        XCTAssertNotNil(settings.vaultKeyFileReference)
        XCTAssertEqual(try storage.loadIndex()?.entry(for: note.id), entry)
    }

    func testWrongKeyFailsBeforeConvertingAnyFiles() async throws {
        try await store.createKeyFile(at: root.appendingPathComponent("test.snkey"))
        let first = try await store.createNote(body: "First secret", isEncrypted: true)
        let second = try await store.createNote(body: "Second secret", isEncrypted: true)
        let entry = try XCTUnwrap(storage.loadIndex()?.entry(for: second.id))
        let url = root.appendingPathComponent(entry.fileName)
        let file = try storage.loadMarkdownFile(at: url)
        let wrongCiphertext = try CryptoService.shared.encryptMarkdownBody("Other key", using: SymmetricKey(size: .bits256))
        try storage.saveMarkdownFile(MarkdownNoteFile(noteId: file.noteId, createdAt: file.createdAt,
                                                    updatedAt: file.updatedAt, title: file.title, body: wrongCiphertext), at: url)
        do {
            _ = try await store.decryptAllEncryptedNotesAndRemoveKey()
            XCTFail("Wrong key must stop conversion")
        } catch {
            XCTAssertEqual(error as? VaultKeyFileError, .keyMismatch)
        }
        XCTAssertEqual(try storage.loadIndex()?.entry(for: first.id)?.mode, .encrypted)
        XCTAssertEqual(store.encryptedEntryCount, 2)
        XCTAssertNotNil(settings.vaultKeyFileReference)
    }
}

nonisolated private final class ConversionTestStorage: VaultStorage, @unchecked Sendable {
    let containerURL: URL?
    var pendingURL: URL?
    var beforeWrite: (@Sendable (MarkdownNoteFile) throws -> Void)?
    var isAvailable: Bool { true }
    init(root: URL) throws {
        containerURL = root
        try FileManager.default.createDirectory(at: root.appendingPathComponent("trash"), withIntermediateDirectories: true)
    }
    func initializeVault() async throws {}
    func loadIndex() throws -> NoteIndex? {
        let url = containerURL!.appendingPathComponent("notes.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(NoteIndex.self, from: Data(contentsOf: url))
    }
    func saveIndex(_ index: NoteIndex) throws {
        try JSONEncoder().encode(index).write(to: containerURL!.appendingPathComponent("notes.json"), options: .atomic)
    }
    func loadMarkdownFile(at url: URL) throws -> MarkdownNoteFile {
        if url == pendingURL { throw StorageError.iCloudDownloadPending }
        guard FileManager.default.fileExists(atPath: url.path) else { throw StorageError.fileNotFound }
        return try MarkdownNoteFile.parse(from: Data(contentsOf: url))
    }
    func saveMarkdownFile(_ file: MarkdownNoteFile, at url: URL) throws {
        try beforeWrite?(file)
        try file.render().write(to: url, options: .atomic)
    }
}
