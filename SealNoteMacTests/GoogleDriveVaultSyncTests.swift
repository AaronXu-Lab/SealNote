import Foundation
import XCTest
@testable import Seal_Note

final class GoogleDriveVaultSyncTests: XCTestCase {
    func testRoundTripTransfersEncryptedMarkdownTrashAndAttachments() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = sync(in: directory, device: "source")
        let destination = sync(in: directory, device: "destination")
        let snapshot = try fixture("snenc:v1:ciphertext", inTrash: true)
        try snapshot.install(at: source.root)
        let drive = TestDriveTransport()

        let uploaded = try await source.sync(using: drive, atLaunch: false)
        XCTAssertEqual(uploaded, .uploaded)
        let downloaded = try await destination.sync(using: drive, atLaunch: true)
        XCTAssertEqual(downloaded, .downloaded)
        XCTAssertEqual(try GoogleDriveSnapshot.capture(at: destination.root)?.files, snapshot.files)

        let current = try await destination.sync(using: drive, atLaunch: false)
        XCTAssertEqual(current, .current)
        let revisions = await drive.revisions()
        XCTAssertEqual(revisions.count, 1)
    }

    func testLiveSyncDefersRemoteReplacementAndLaunchAppliesIt() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = sync(in: directory, device: "source")
        let destination = sync(in: directory, device: "destination")
        let base = try fixture("base")
        try base.install(at: source.root)
        let drive = TestDriveTransport()
        _ = try await source.sync(using: drive, atLaunch: false)
        _ = try await destination.sync(using: drive, atLaunch: true)

        let newer = try fixture("cloud edit")
        try newer.install(at: source.root)
        _ = try await source.sync(using: drive, atLaunch: false)
        do {
            _ = try await destination.sync(using: drive, atLaunch: false)
            XCTFail("Expected restart before replacing the mounted vault")
        } catch GoogleDriveError.restartRequired {}
        XCTAssertEqual(try GoogleDriveSnapshot.capture(at: destination.root)?.files, base.files)

        _ = try await destination.sync(using: drive, atLaunch: true)
        XCTAssertEqual(try GoogleDriveSnapshot.capture(at: destination.root)?.files, newer.files)
    }

    func testConcurrentLocalEditPreservesBothVersions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = sync(in: directory, device: "first")
        let second = sync(in: directory, device: "second")
        try fixture("base").install(at: first.root)
        let drive = TestDriveTransport()
        _ = try await first.sync(using: drive, atLaunch: false)
        _ = try await second.sync(using: drive, atLaunch: true)

        let local = try fixture("local edit")
        try local.install(at: second.root)
        try fixture("remote edit").install(at: first.root)
        _ = try await first.sync(using: drive, atLaunch: false)

        do {
            _ = try await second.sync(using: drive, atLaunch: true)
            XCTFail("Expected a conflict")
        } catch GoogleDriveError.conflict {}
        XCTAssertEqual(try GoogleDriveSnapshot.capture(at: second.root)?.files, local.files)
        let revisions = await drive.revisions()
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.filter(\.storesSnapshot).count, 1)
    }

    func testRetryRecognizesCommittedUploadWhenResponseWasLost() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let device = sync(in: directory, device: "source")
        try fixture("initial").install(at: device.root)
        let drive = TestDriveTransport()
        await drive.loseNextResponse()
        do {
            _ = try await device.sync(using: drive, atLaunch: false)
            XCTFail("Expected a timeout")
        } catch URLError.timedOut {}

        try fixture("edit after timeout").install(at: device.root)
        let uploaded = try await device.sync(using: drive, atLaunch: false)
        XCTAssertEqual(uploaded, .uploaded)
        let revisions = await drive.revisions()
        XCTAssertEqual(try GoogleDriveVaultSync.history(from: revisions).count, 2)
    }

    func testLaunchRecoversVaultInterruptedBeforeDescriptorWasWritten() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = sync(in: directory, device: "source")
        let destination = sync(in: directory, device: "destination")
        let snapshot = try fixture("remote")
        try snapshot.install(at: source.root)
        try FileManager.default.createDirectory(at: destination.root, withIntermediateDirectories: true)
        let emptyIndex = try JSONEncoder.default.encode(NoteIndex())
        try emptyIndex.write(to: destination.root.appendingPathComponent("notes.json"))

        let drive = TestDriveTransport()
        _ = try await source.sync(using: drive, atLaunch: false)
        _ = try await destination.sync(using: drive, atLaunch: true)
        XCTAssertEqual(try GoogleDriveSnapshot.capture(at: destination.root)?.files, snapshot.files)
    }

    func testRejectsDivergedRemoteHistoryAndUnsafePaths() throws {
        let first = GoogleDriveRevision(fileID: "one", parent: GoogleDriveRevision.genesis, digest: String(repeating: "a", count: 64))
        let second = GoogleDriveRevision(fileID: "two", parent: first.parent, digest: String(repeating: "b", count: 64))
        XCTAssertThrowsError(try GoogleDriveVaultSync.history(from: [first, second]))
        let duplicate = try GoogleDriveRevision(fileID: "repeat", name: first.name)
        XCTAssertEqual(try GoogleDriveVaultSync.history(from: [first, duplicate]).count, 1)
        var files = try fixture("safe").files
        files["attachments/../unexpected"] = Data()
        XCTAssertThrowsError(try GoogleDriveSnapshot(files: files).validated())
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func sync(in directory: URL, device: String) -> GoogleDriveVaultSync {
        GoogleDriveVaultSync(
            root: directory.appendingPathComponent("\(device)/Vault", isDirectory: true),
            fileIO: VaultFileIO()
        )
    }

    private func fixture(_ body: String, inTrash: Bool = false) throws -> GoogleDriveSnapshot {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let note = MarkdownNoteFile(noteId: "note", createdAt: now, updatedAt: now, title: "便签", body: body)
        let entry = NoteIndexEntry(
            noteId: note.noteId, fileName: "便签.md", mode: note.isEncrypted ? .encrypted : .plain,
            location: inTrash ? .trash : .notes, deletedAt: inTrash ? now : nil
        )
        let descriptor = VaultDescriptor(vaultId: "vault", createdAt: now, schemaVersion: 1)
        let prefix = inTrash ? "trash/" : ""
        return GoogleDriveSnapshot(files: [
            "notes.json": try JSONEncoder.default.encode(NoteIndex(entries: [entry])),
            ".meta/vault.json": try JSONEncoder.default.encode(descriptor),
            "\(prefix)便签.md": try note.render(),
            "\(prefix)attachments/note/photo.bin": Data([1, 2, 3])
        ])
    }
}

private actor TestDriveTransport: GoogleDriveTransport {
    private var files: [(GoogleDriveRevision, Data)] = []
    private var dropResponse = false

    func loseNextResponse() { dropResponse = true }

    func revisions() -> [GoogleDriveRevision] {
        files.map(\.0)
    }

    func download(_ revision: GoogleDriveRevision) throws -> Data {
        guard let data = files.first(where: { $0.0.id == revision.id })?.1 else {
            throw GoogleDriveError.response(404)
        }
        return data
    }

    func upload(_ data: Data, revision: GoogleDriveRevision) throws {
        let stored = GoogleDriveRevision(fileID: UUID().uuidString, parent: revision.parent, digest: revision.digest)
        files.append((stored, data))
        if dropResponse {
            dropResponse = false
            throw URLError(.timedOut)
        }
    }

    func retire(_ revision: GoogleDriveRevision, markerExists: Bool) {
        if !markerExists {
            let marker = GoogleDriveRevision(
                fileID: UUID().uuidString, parent: revision.parent, digest: revision.digest, storesSnapshot: false
            )
            files.append((marker, Data()))
        }
        files.removeAll { $0.0.fileID == revision.fileID }
    }
}
