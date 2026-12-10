import Foundation

nonisolated struct GoogleDriveVaultSync {
    enum Result: Equatable {
        case current
        case downloaded
        case uploaded
        case changesPending
    }

    struct SyncState: Codable {
        var base: String?
        var pendingUpload: String?
        var pendingDownload: String?
    }

    let root: URL
    let fileIO: VaultFileIO

    private var stateURL: URL {
        root.deletingLastPathComponent().appendingPathComponent("sync.json")
    }

    func sync(using transport: any GoogleDriveTransport, atLaunch: Bool) async throws -> Result {
        let remoteFiles = try await transport.revisions()
        let history = try Self.history(from: remoteFiles)
        let tip = history.last
        if tip?.storesSnapshot == false { throw GoogleDriveError.missingHistory }
        let revisions = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        var state = try loadState()
        let snapshot = try await fileIO.perform { try GoogleDriveSnapshot.capture(at: root) }
        let localDigest = snapshot?.digest

        if let pending = state.pendingUpload, revisions[pending] != nil {
            state.base = pending
            state.pendingUpload = nil
            try saveState(state)
        }
        if let pending = state.pendingDownload,
           let revision = revisions[pending], revision.digest == localDigest {
            state.base = pending
            state.pendingDownload = nil
            try saveState(state)
        }
        let base = state.base.flatMap { revisions[$0] }
        if state.base != nil, base == nil { throw GoogleDriveError.missingHistory }

        if let tip, tip.digest == localDigest {
            try saveState(SyncState(base: tip.id))
            if !atLaunch { try await retireHistory(remoteFiles, keeping: tip.id, using: transport) }
            return .current
        }
        if let tip, tip.id != base?.id || snapshot == nil {
            let isUnusedVault = base == nil && snapshot?.isEmptyVault == true
            guard snapshot == nil || isUnusedVault || localDigest == base?.digest else { throw GoogleDriveError.conflict }
            guard atLaunch else { throw GoogleDriveError.restartRequired }
            let data = try await transport.download(tip)
            guard data.count <= GoogleDriveSnapshot.maxBytes else { throw GoogleDriveError.tooLarge }
            let downloaded = try PropertyListDecoder().decode(GoogleDriveSnapshot.self, from: data).validated()
            guard downloaded.digest == tip.digest else { throw GoogleDriveError.invalidSnapshot }
            state.pendingDownload = tip.id
            try saveState(state)
            try await fileIO.perform { try downloaded.install(at: root) }
            try saveState(SyncState(base: tip.id))
            return .downloaded
        }

        guard let snapshot, base != nil || !snapshot.isEmptyVault else { return .current }
        guard !atLaunch else { return .changesPending }
        let revision = GoogleDriveRevision(fileID: "", parent: tip?.id ?? GoogleDriveRevision.genesis, digest: snapshot.digest)
        let data = try snapshot.encoded()
        state.pendingUpload = revision.id
        try saveState(state)
        try await transport.upload(data, revision: revision)
        try saveState(SyncState(base: revision.id))
        try await retireHistory(remoteFiles, keeping: revision.id, using: transport)
        return .uploaded
    }

    /// Treat only a complete, non-branching chain as authoritative. Repeated uploads
    /// of identical content and parent can create the same logical revision twice.
    static func history(from revisions: [GoogleDriveRevision]) throws -> [GoogleDriveRevision] {
        var byParent: [String: GoogleDriveRevision] = [:]
        for revision in revisions {
            if let existing = byParent[revision.parent] {
                guard existing.id == revision.id else { throw GoogleDriveError.conflict }
                if existing.storesSnapshot { continue }
            }
            byParent[revision.parent] = revision
        }
        var chain: [GoogleDriveRevision] = []
        var parent = GoogleDriveRevision.genesis
        while let next = byParent.removeValue(forKey: parent) {
            chain.append(next)
            parent = next.id
        }
        guard byParent.isEmpty else { throw GoogleDriveError.missingHistory }
        return chain
    }

    private func retireHistory(
        _ remoteFiles: [GoogleDriveRevision], keeping tip: String, using transport: any GoogleDriveTransport
    ) async throws {
        var markers = Set(remoteFiles.filter { !$0.storesSnapshot }.map(\.id))
        for revision in remoteFiles where revision.id != tip && revision.storesSnapshot {
            try await transport.retire(revision, markerExists: markers.contains(revision.id))
            markers.insert(revision.id)
        }
    }

    private func loadState() throws -> SyncState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return SyncState() }
        return try Foundation.JSONDecoder().decode(SyncState.self, from: Data(contentsOf: stateURL))
    }

    private func saveState(_ state: SyncState) throws {
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Foundation.JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }
}
