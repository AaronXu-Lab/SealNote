import Foundation
import SwiftUI
import Combine
import CryptoKit

#if os(iOS)
import UIKit
#endif

#if os(macOS)
import ImageIO
import UniformTypeIdentifiers
#endif

nonisolated enum VaultState: Equatable {
    case loading
    case ready
    case error(message: String)

    static func == (lhs: VaultState, rhs: VaultState) -> Bool {
        switch (lhs, rhs) {
        case (.loading, .loading): return true
        case (.ready, .ready): return true
        case (.error(let l), .error(let r)): return l == r
        default: return false
        }
    }
}

#if os(macOS)
nonisolated enum MacVaultKeyStatus: Equatable {
    case noReference
    case available
    case invalid(VaultKeyFileError)
}
#endif

#if os(iOS)
nonisolated enum IOSVaultKeyStatus: Equatable {
    case noReference
    case available
    case invalid(VaultKeyFileError)
}
#endif

nonisolated enum CloudNoteDownloadState: Equatable {
    case queued
    case downloading
    case failed(String)
}

nonisolated struct EncryptedNoteInfo: Identifiable, Equatable {
    let id: String
    let url: URL
    let title: String
    let ciphertextPreview: String
    let fileSize: Int
    let createdAt: Date
    let updatedAt: Date
}

@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    @Published private(set) var state: VaultState = .loading
    @Published private(set) var decryptedNotes: [Note] = [] {
        didSet {
            #if os(iOS)
            invalidateMobileListSnapshot()
            #endif
        }
    }
    @Published private(set) var plainNotes: [Note] = [] {
        didSet {
            #if os(iOS)
            invalidateMobileListSnapshot()
            #endif
        }
    }
    @Published private(set) var lockedEncryptedNotes: [EncryptedNoteInfo] = [] {
        didSet {
            #if os(iOS)
            invalidateMobileListSnapshot()
            #endif
        }
    }
    @Published private(set) var trashNotes: [TrashNote] = []
    @Published var selectedTag: String? {
        didSet {
            #if os(iOS)
            mobileFilteredSnapshot = nil
            #endif
        }
    }
    @Published var searchText: String = "" {
        didSet {
            #if os(iOS)
            mobileFilteredSnapshot = nil
            #endif
        }
    }
    @Published var lastError: String?
    @Published var needsKeyExport: Bool = false {
        didSet { settings.needsKeyExportPending = needsKeyExport }
    }

    #if os(iOS)
    @Published private(set) var cloudNoteDownloadStates: [String: CloudNoteDownloadState] = [:]
    #endif

    private(set) var googleDriveAccountID: String?
    private var storage: VaultStorage
    private let cryptoService = CryptoService.shared
    private let keyStore: KeyStore
    private let keyManager = VaultKeyManager.shared
    private let settings: SettingsStore
    private let identityStore: VaultIdentityStore
    /// Serial off-main lane for all disk mutations, so concurrent saves neither
    /// interleave on disk nor block the main actor (P0/P1-2).
    private let fileIO = VaultFileIO()
    private var initializationInProgress = false

    private var vaultId: String?
    private var currentKey: CryptoKit.SymmetricKey?
    private var noteIndex: NoteIndex = NoteIndex() {
        didSet {
            #if os(iOS)
            invalidateMobileListSnapshot()
            #endif
        }
    }
    private var pendingDownloadRetryTask: Task<Void, Never>?
    @Published private(set) var pendingDownloadCount = 0
    #if os(iOS)
    private var cloudOnlyPlainNoteIDs = Set<String>()
    private var cloudDownloadQueue: [String] = []
    private var queuedCloudDownloadIDs = Set<String>()
    private var activeCloudDownloadIDs = Set<String>()
    private var cloudDownloadRetryCounts: [String: Int] = [:]
    private var cloudDownloadPumpTask: Task<Void, Never>?
    private var automaticCloudDownloadsEnabled = false
    #endif

    private struct LoadedNotesSnapshot {
        let currentKey: CryptoKit.SymmetricKey?
        let resetPreferredModeToPlain: Bool
        let plainNotes: [Note]
        let decryptedNotes: [Note]
        let lockedEncryptedNotes: [EncryptedNoteInfo]
        let trashNotes: [TrashNote]
        let noteIndex: NoteIndex
        let pendingDownloadKeys: Set<String>
        #if os(iOS)
        let cloudOnlyPlainNoteIDs: Set<String>
        #endif
    }

    private struct PreparedIndexResult {
        let index: NoteIndex
        let removedMissingFiles: [String]
        let pendingDownloadKeys: Set<String>
        let discoveredFileCount: Int
    }

    private struct ReconciledIndexResult {
        let missingFiles: [String]
        let pendingDownloadKeys: Set<String>
        let changed: Bool
    }

    private struct DiscoveredIndexResult {
        let discoveredFileCount: Int
        let pendingDownloadKeys: Set<String>
        let changed: Bool
    }

    private enum KeyReloadMode {
        case keychain
        case explicit(CryptoKit.SymmetricKey?)
    }

    init(storage: VaultStorage? = nil, settings: SettingsStore? = nil, keyStore: KeyStore = KeychainStore.shared) {
        let resolvedSettings = settings ?? .shared
        self.managesLibraries = storage == nil
        self.storage = storage ?? FolderStorage(containerURL: nil)
        self.settings = resolvedSettings
        self.keyStore = keyStore
        self.identityStore = VaultIdentityStore(defaults: resolvedSettings.userDefaults, keyStore: keyStore)
        if managesLibraries { selection = StorageSelection.restore(from: resolvedSettings.userDefaults) }
    }

    #if DEBUG
    func configureForTesting(
        vaultId: String,
        key: CryptoKit.SymmetricKey? = nil,
        decryptedNotes: [Note] = [],
        plainNotes: [Note] = [],
        lockedEncryptedNotes: [EncryptedNoteInfo] = [],
        trashNotes: [TrashNote] = [],
        cloudOnlyPlainNoteIDs: Set<String> = []
    ) {
        self.vaultId = vaultId
        self.currentKey = key
        self.decryptedNotes = decryptedNotes
        self.plainNotes = plainNotes
        self.lockedEncryptedNotes = lockedEncryptedNotes
        self.trashNotes = trashNotes
        self.noteIndex = NoteIndex()
        self.state = .ready
        #if os(iOS)
        self.cloudOnlyPlainNoteIDs = cloudOnlyPlainNoteIDs
        #endif
    }
    #endif

    var isKeyLoaded: Bool {
        if managesLibraries { return defaultLibrary?.isKeyLoaded ?? false }
        #if DEBUG
        if currentKey != nil {
            return true
        }
        #endif
        #if os(macOS)
        if case .available = macKeyStatus {
            return true
        }
        return false
        #else
        if case .available = iosKeyStatus {
            return true
        }
        return false
        #endif
    }

    #if os(macOS)
    var hasKeyReference: Bool {
        settings.vaultKeyFileReference != nil
    }

    var keyFileDisplayPath: String? {
        settings.vaultKeyFileReference?.displayPath
    }

    var macKeyStatus: MacVaultKeyStatus {
        guard hasKeyReference else { return .noReference }
        do {
            _ = try loadConfiguredKeyFile()
            return .available
        } catch let error as VaultKeyFileError {
            return .invalid(error)
        } catch {
            return .invalid(.invalidFile)
        }
    }

    var isConfiguredKeyFileAvailable: Bool {
        if case .available = macKeyStatus {
            return true
        }
        return false
    }
    #endif

    #if os(iOS)
    var hasKeyReference: Bool {
        guard let vId = vaultId else { return false }
        return keyStore.hasKey(forVaultId: vId)
    }

    var iosKeyStatus: IOSVaultKeyStatus {
        if managesLibraries { return defaultLibrary?.iosKeyStatus ?? .noReference }
        do {
            _ = try loadStoredIOSKey()
            return .available
        } catch KeychainError.notFound {
            return .noReference
        } catch let error as VaultKeyFileError {
            return .invalid(error)
        } catch CryptoError.invalidKeyLength, CryptoError.invalidKeyMaterial {
            return .invalid(.invalidFile)
        } catch let error as KeychainError {
            switch error {
            case .notFound:
                return .noReference
            default:
                return .invalid(.permissionDenied)
            }
        } catch {
            return .invalid(.invalidFile)
        }
    }
    #endif

    // The shared store presents a union. Each child owns its own index, key and I/O queue.
    private let managesLibraries: Bool
    @Published private(set) var selection = StorageSelection()
    @Published private(set) var locationErrors: [StorageDestination: String] = [:]
    @Published private(set) var pendingLocation: StorageLocation?
    private var libraries: [StorageDestination: VaultStore] = [:]
    private var namespace = ""
    private var changingLocations = false

    var enabledDestinations: [StorageDestination] {
        StorageDestination.allCases.filter { libraries[$0] != nil }
    }

    var defaultDestination: StorageDestination? {
        if let preferred = selection.preferred, libraries[preferred] != nil { return preferred }
        return enabledDestinations.first
    }

    private var defaultLibrary: VaultStore? { defaultDestination.flatMap { libraries[$0] } }
    var storageContainerURL: URL? { managesLibraries ? defaultLibrary?.storage.containerURL : storage.containerURL }
    var activeRoots: [URL] { enabledDestinations.compactMap { libraries[$0]?.storage.containerURL } }
    var needsLocation: Bool { managesLibraries ? libraries.isEmpty : storage.containerURL == nil }
    var isSystemFolder: Bool { managesLibraries ? libraries.keys.contains { $0 != .googleDrive } : storage is FolderStorage && googleDriveAccountID == nil && !needsLocation }

    func locationLabel(_ destination: StorageDestination) -> String? {
        if case .drive(_, _, let name) = selection.locations[destination] { return name }
        return libraries[destination]?.storage.containerURL?.lastPathComponent
    }

    func sourceLabel(for id: String) -> String? {
        guard let source = enabledDestinations.first(where: { libraries[$0]?.owns(id) == true }) else { return nil }
        return source == .folder ? (locationLabel(source) ?? source.title) : source.title
    }

    func setDefault(_ destination: StorageDestination) throws {
        guard libraries[destination] != nil else { throw StorageError.locationUnavailable }
        var next = selection
        next.preferred = destination
        try next.persist(to: settings.userDefaults)
        selection = next
    }

    private func owns(_ id: String) -> Bool { !namespace.isEmpty && id.hasPrefix(namespace) }
    private func scoped(_ note: Note) -> Note { note.identified(by: namespace + note.id) }

    private func owner(_ id: String) throws -> (VaultStore, String) {
        guard let child = libraries.values.first(where: { $0.owns(id) }) else { throw StorageError.locationUnavailable }
        return (child, String(id.dropFirst(child.namespace.count)))
    }

    private func publishLibraries() {
        let stores = enabledDestinations.compactMap { libraries[$0] }
        plainNotes = stores.flatMap { store in store.plainNotes.map(store.scoped) }
        decryptedNotes = stores.flatMap { store in store.decryptedNotes.map(store.scoped) }
        lockedEncryptedNotes = stores.flatMap { store in
            store.lockedEncryptedNotes.map { $0.identified(by: store.namespace + $0.id) }
        }
        trashNotes = stores.flatMap { store in
            store.trashNotes.map { $0.identified(by: store.namespace + $0.id) }
        }.sorted { $0.deletedAt > $1.deletedAt }
        googleDriveAccountID = libraries[.googleDrive]?.googleDriveAccountID
        pendingDownloadCount = stores.reduce(0) { $0 + $1.pendingDownloadCount }
        state = stores.isEmpty ? .error(message: StorageError.locationUnavailable.localizedDescription) : .ready
    }

    private func mount(_ location: StorageLocation, at source: StorageDestination) async throws {
        let drive = GoogleDriveSyncStore.shared
        let backend: FolderStorage
        switch location {
        case .folder:
            backend = try location.openFolder()
        case .drive:
            backend = drive.storage(for: location)
        }
        guard let root = backend.containerURL else { throw StorageError.locationUnavailable }
        let path = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard !activeRoots.contains(where: {
            let other = $0.resolvingSymlinksInPath().standardizedFileURL.path
            return path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
        }) else { throw SelectionError.overlap }
        let child = VaultStore(storage: backend, settings: settings, keyStore: keyStore)
        child.namespace = source.rawValue + "-" + GoogleDriveSnapshot.sha256(Data(path.utf8)) + ":"
        if case .drive(let account, _, _) = location {
            drive.activate(location)
            child.googleDriveAccountID = account
        }
        await child.initialize()
        if case .error(let message) = child.state {
            if source == .googleDrive { drive.deactivate(preservingFailure: true) }
            throw SelectionError.unavailable(message)
        }
        guard child.state == .ready else { throw VaultError.notReady }
        libraries[source] = child
        locationErrors[source] = nil
    }

    private func restoreLibraries() async {
        guard !changingLocations else { return }
        changingLocations = true
        defer { changingLocations = false }
        for source in StorageDestination.allCases where selection.checked.contains(source) && libraries[source] == nil {
            guard let location = selection.locations[source] else { continue }
            do { try await mount(location, at: source) }
            catch { locationErrors[source] = error.localizedDescription }
        }
        publishLibraries()
        #if os(iOS)
        if !needsLocation { await cleanupAbandonedIPadDrafts() }
        #endif
    }

    func selectLocation(_ location: StorageLocation, as source: StorageDestination? = nil) async throws {
        guard !changingLocations else { throw VaultError.notReady }
        let destination: StorageDestination
        switch location {
        case .drive: destination = .googleDrive
        case .folder: destination = source ?? .folder
        }
        changingLocations = true
        defer { changingLocations = false }
        var next = selection
        next.locations[destination] = location
        next.setChecked(true, for: destination)
        if let current = libraries[destination] {
            if case .folder = location { _ = try location.openFolder() }
            try await current.flushDrive()
            try next.persist(to: settings.userDefaults)
            pendingLocation = location
            return
        }
        try await mount(location, at: destination)
        try next.persist(to: settings.userDefaults)
        selection = next
        publishLibraries()
        locationsChanged()
    }

    func setEnabled(_ enabled: Bool, for source: StorageDestination) async throws {
        guard !changingLocations else { throw VaultError.notReady }
        if enabled, let saved = selection.locations[source] {
            try await selectLocation(saved, as: source)
            return
        }
        var next = selection
        next.setChecked(enabled, for: source)
        if !enabled, let current = libraries[source] {
            changingLocations = true
            defer { changingLocations = false }
            try await current.flushDrive()
            if source == .googleDrive { GoogleDriveSyncStore.shared.deactivate() }
            libraries[source] = nil
            locationErrors[source] = nil
        }
        try next.persist(to: settings.userDefaults)
        selection = next
        publishLibraries()
        locationsChanged()
    }

    private func flushDrive() async throws {
        if let account = googleDriveAccountID, let root = storage.containerURL {
            try await GoogleDriveSyncStore.shared.flushBeforeSwitch(vault: self, accountID: account, root: root, fileIO: fileIO)
        }
    }

    private func locationsChanged() {
        #if os(macOS)
        guard self === VaultStore.shared else { return }
        VaultExternalChangeMonitor.shared.stop()
        guard !needsLocation else { return }
        CLIServiceCoordinator.shared.vaultDidBecomeReady()
        VaultExternalChangeMonitor.shared.start()
        MacMenuBarController.shared.resumeAfterSelection()
        #endif
    }

    private enum SelectionError: LocalizedError {
        case overlap, unavailable(String)
        var errorDescription: String? {
            switch self {
            case .overlap: "请为每个笔记库选择不同的目录，目录之间不能嵌套。"
            case .unavailable(let reason): reason
            }
        }
    }

    func syncGoogleDriveNow() async {
        if managesLibraries {
            await libraries[.googleDrive]?.syncGoogleDriveNow()
            return
        }
        guard state == .ready, let googleDriveAccountID, let root = storage.containerURL else { return }
        await GoogleDriveSyncStore.shared.syncNow(vault: self, root: root, accountID: googleDriveAccountID, fileIO: fileIO)
    }

    #if os(iOS)
    // Derived data only: VaultStore remains the owner of all note mutations.
    private var mobileReadableSnapshot: [Note]?
    private var mobileFilteredSnapshot: [NoteListItem]?
    private var mobileTagSnapshot: [TagCount]?
    private var mobileTagSetting: Bool?
    private struct MobileTagEntry {
        let body: String
        let tags: [String]
    }
    private var mobileTags: [String: MobileTagEntry] = [:]

    private func invalidateMobileListSnapshot() {
        mobileReadableSnapshot = nil
        mobileFilteredSnapshot = nil
        mobileTagSnapshot = nil
    }

    private func prepareMobileTagSetting() {
        let value = settings.excludeHexColorsFromTags
        if mobileTagSetting != value {
            mobileTagSetting = value
            mobileTags.removeAll()
            mobileFilteredSnapshot = nil
            mobileTagSnapshot = nil
        }
    }

    private func mobileTags(for note: Note) -> [String] {
        guard !note.isEncrypted else { return [] }
        prepareMobileTagSetting()
        if let cached = mobileTags[note.id], cached.body == note.body { return cached.tags }
        let tags = Array(TagParser.tags(in: note.body, excludingHexColors: settings.excludeHexColorsFromTags))
        mobileTags[note.id] = MobileTagEntry(body: note.body, tags: tags)
        return tags
    }
    #endif

    var readableNotes: [Note] {
        #if os(iOS)
        if let mobileReadableSnapshot { return mobileReadableSnapshot }
        #endif
        let result = (plainNotes + decryptedNotes).sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt > $1.createdAt
            }
            return $0.id < $1.id
        }
        #if os(iOS)
        mobileReadableSnapshot = result
        let plainIDs = Set(plainNotes.map(\.id))
        mobileTags = mobileTags.filter { plainIDs.contains($0.key) }
        #endif
        return result
    }

    func displayTitle(for note: Note, emptyTitle: String = NoteTitleFormatter.emptyTitle) -> String {
        if managesLibraries, let (child, id) = try? owner(note.id) {
            return child.displayTitle(for: note.identified(by: id), emptyTitle: emptyTitle)
        }
        if let entry = noteIndex.entry(for: note.id) {
            #if os(macOS)
            if Self.hasIDFileName(entry) {
                let file = Self.urlForEntry(entry, storage: storage).flatMap { try? storage.loadMarkdownFile(at: $0) }
                return Self.stableExistingTitle(for: entry, mdFile: file)
                    ?? NoteTitleFormatter.displayTitle(from: note.body, emptyTitle: emptyTitle)
            }
            #endif
            let fileTitle = NoteTitleFormatter.displayTitle(fromFileName: entry.fileName, emptyTitle: "")
            if !fileTitle.isEmpty {
                return fileTitle
            }
        }
        return NoteTitleFormatter.displayTitle(from: note.body, emptyTitle: emptyTitle)
    }

    func hasStableTitle(for note: Note) -> Bool {
        if managesLibraries, let (child, id) = try? owner(note.id) {
            return child.hasStableTitle(for: note.identified(by: id))
        }
        guard let entry = noteIndex.entry(for: note.id) else { return false }
        let mdFile = Self.urlForEntry(entry, storage: storage).flatMap { try? storage.loadMarkdownFile(at: $0) }
        return Self.stableExistingTitle(for: entry, mdFile: mdFile) != nil
    }

    func noteMatchesSearch(_ note: Note, searchText: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }

        if note.isEncrypted {
            return displayTitle(for: note, emptyTitle: "").localizedCaseInsensitiveContains(query)
        }

        return displayTitle(for: note, emptyTitle: "").localizedCaseInsensitiveContains(query)
            || note.body.localizedCaseInsensitiveContains(query)
    }

    func lockedNoteMatchesSearch(_ info: EncryptedNoteInfo, searchText: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return info.title.localizedCaseInsensitiveContains(query)
    }

    var filteredNotes: [NoteListItem] {
        #if os(iOS)
        prepareMobileTagSetting()
        if let mobileFilteredSnapshot { return mobileFilteredSnapshot }
        #endif
        var readable = readableNotes
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        if let tag = selectedTag {
            readable = readable.filter { note in
                #if os(iOS)
                return !note.isEncrypted && mobileTags(for: note).contains(tag)
                #else
                return !note.isEncrypted
                    && TagParser.tags(
                        in: note.body,
                        excludingHexColors: settings.excludeHexColorsFromTags
                    ).contains(tag)
                #endif
            }
        }

        if !query.isEmpty {
            readable = readable.filter { noteMatchesSearch($0, searchText: query) }
        }

        var items: [NoteListItem] = readable.map { .readable($0) }

        if selectedTag == nil {
            let locked = query.isEmpty
                ? lockedEncryptedNotes
                : lockedEncryptedNotes.filter { lockedNoteMatchesSearch($0, searchText: query) }
            items.append(contentsOf: locked.map { .locked($0) })
        }

        let result = items.sorted(by: NoteListOrdering.newestCreatedFirst)
        #if os(iOS)
        mobileFilteredSnapshot = result
        #endif
        return result
    }

    var allTags: [TagCount] {
        #if os(iOS)
        prepareMobileTagSetting()
        if let mobileTagSnapshot { return mobileTagSnapshot }
        #endif
        var counts: [String: Int] = [:]
        // Encrypted-note tags remain private even while the note is open and
        // decrypted in this process. They must not leak into global filters.
        for note in readableNotes where !note.isEncrypted {
            #if os(iOS)
            let tags = mobileTags(for: note)
            #else
            let tags = TagParser.tags(in: note.body, excludingHexColors: settings.excludeHexColorsFromTags)
            #endif
            for tag in tags {
                counts[tag, default: 0] += 1
            }
        }
        let result = counts
            .map { TagCount(tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag < rhs.tag
            }
        #if os(iOS)
        mobileTagSnapshot = result
        #endif
        return result
    }

    var trashCount: Int { trashNotes.count }

    var readableNoteCount: Int { plainNotes.count + decryptedNotes.count }
    var encryptedNoteCount: Int { decryptedNotes.count + lockedEncryptedNotes.count }
    var encryptedEntryCount: Int {
        if managesLibraries { return libraries.values.reduce(0) { $0 + $1.encryptedEntryCount } }
        return noteIndex.entries.filter { $0.mode == .encrypted }.count
    }
    var lockedNoteCount: Int { lockedEncryptedNotes.count }
    var totalNoteCount: Int { readableNoteCount + lockedEncryptedNotes.count }

    #if os(iOS)
    func isCloudOnly(_ note: Note) -> Bool {
        cloudOnlyPlainNoteIDs.contains(note.id)
    }

    func cloudDownloadState(for noteID: String) -> CloudNoteDownloadState? {
        cloudNoteDownloadStates[noteID]
    }

    func noteForEditing(noteID: String) async throws -> Note {
        if let note = readableNotes.first(where: { $0.id == noteID }), !isCloudOnly(note) {
            return note
        }

        guard cloudOnlyPlainNoteIDs.contains(noteID) else {
            throw StorageError.fileNotFound
        }

        prioritizeCloudDownload(noteID: noteID)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let note = readableNotes.first(where: { $0.id == noteID }), !isCloudOnly(note) {
                return note
            }
            if case .failed = cloudNoteDownloadStates[noteID] {
                retryCloudDownload(noteID: noteID)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            try Task.checkCancellation()
        }

        let message: String
        if case .failed(let error) = cloudNoteDownloadStates[noteID] {
            message = error
        } else {
            message = StorageError.iCloudDownloadPending.localizedDescription
        }
        throw CloudNoteDownloadError.failed(message)
    }

    func openCloudOnlyNote(_ note: Note) async throws -> Note {
        try await noteForEditing(noteID: note.id)
    }

    func prioritizeCloudDownload(noteID: String) {
        guard cloudOnlyPlainNoteIDs.contains(noteID) else { return }
        enqueueCloudDownloads([noteID], atFront: true)
        startCloudDownloadPumpIfNeeded()
    }

    func retryCloudDownload(noteID: String) {
        guard cloudOnlyPlainNoteIDs.contains(noteID) else { return }
        cloudDownloadRetryCounts[noteID] = 0
        enqueueCloudDownloads([noteID], atFront: true)
        startCloudDownloadPumpIfNeeded()
    }

    func resumeAutomaticCloudDownloads() {
        guard isSystemFolder else { return }
        automaticCloudDownloadsEnabled = true
        let orderedIDs = plainNotes
            .filter { cloudOnlyPlainNoteIDs.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(\.id)
        enqueueCloudDownloads(orderedIDs, atFront: false)
        startCloudDownloadPumpIfNeeded()
    }

    func pauseAutomaticCloudDownloads() {
        automaticCloudDownloadsEnabled = false
        cloudDownloadPumpTask?.cancel()
        cloudDownloadPumpTask = nil
        activeCloudDownloadIDs.removeAll()
    }

    func cleanupAbandonedIPadDrafts() async {
        let registry = IPadTemporaryNoteRegistry.shared
        guard let noteIDs = registry.takeNoteIDsForLaunchCleanup() else { return }
        for noteID in noteIDs {
            guard let note = readableNotes.first(where: { $0.id == noteID }) else {
                registry.finish(noteID)
                continue
            }
            guard !isCloudOnly(note) else { continue }
            if note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await discardEmptyNote(note, body: note.body)
            }
            registry.finish(noteID)
        }
    }

    private func enqueueCloudDownloads(_ noteIDs: [String], atFront: Bool) {
        let newIDs = noteIDs.filter {
            cloudOnlyPlainNoteIDs.contains($0)
                && !queuedCloudDownloadIDs.contains($0)
                && !activeCloudDownloadIDs.contains($0)
        }
        guard !newIDs.isEmpty else { return }
        if atFront {
            cloudDownloadQueue.insert(contentsOf: newIDs, at: 0)
        } else {
            cloudDownloadQueue.append(contentsOf: newIDs)
        }
        queuedCloudDownloadIDs.formUnion(newIDs)
        for noteID in newIDs where cloudNoteDownloadStates[noteID] == nil {
            cloudNoteDownloadStates[noteID] = .queued
        }
        pendingDownloadCount = cloudOnlyPlainNoteIDs.count
        SyncStatusStore.shared.setPendingDownloads(count: pendingDownloadCount)
    }

    private func startCloudDownloadPumpIfNeeded() {
        guard cloudDownloadPumpTask == nil, !cloudDownloadQueue.isEmpty else { return }
        cloudDownloadPumpTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<3 {
                    group.addTask { [weak self] in
                        await self?.runCloudDownloadWorker()
                    }
                }
                await group.waitForAll()
            }
            guard !Task.isCancelled else { return }
            self.cloudDownloadPumpTask = nil
            if !self.cloudDownloadQueue.isEmpty {
                self.startCloudDownloadPumpIfNeeded()
            }
        }
    }

    private func runCloudDownloadWorker() async {
        while !Task.isCancelled {
            guard let noteID = dequeueCloudDownload() else { return }
            do {
                try await downloadCloudNote(noteID: noteID)
                cloudDownloadRetryCounts[noteID] = nil
            } catch is CancellationError {
                return
            } catch {
                let count = cloudDownloadRetryCounts[noteID, default: 0] + 1
                cloudDownloadRetryCounts[noteID] = count
                cloudNoteDownloadStates[noteID] = .failed(error.localizedDescription)
                guard automaticCloudDownloadsEnabled else { continue }
                let delay = min(8, max(1, 1 << min(count - 1, 3)))
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard !Task.isCancelled else { return }
                enqueueCloudDownloads([noteID], atFront: false)
            }
        }
    }

    private func dequeueCloudDownload() -> String? {
        while let noteID = cloudDownloadQueue.first {
            cloudDownloadQueue.removeFirst()
            queuedCloudDownloadIDs.remove(noteID)
            guard cloudOnlyPlainNoteIDs.contains(noteID),
                  !activeCloudDownloadIDs.contains(noteID) else { continue }
            activeCloudDownloadIDs.insert(noteID)
            cloudNoteDownloadStates[noteID] = .downloading
            return noteID
        }
        return nil
    }

    private func downloadCloudNote(noteID: String) async throws {
        defer { activeCloudDownloadIDs.remove(noteID) }
        guard let entry = noteIndex.entry(for: noteID),
              entry.location == .notes,
              entry.mode == .plain,
              let url = Self.urlForEntry(entry, storage: storage) else {
            throw StorageError.fileNotFound
        }

        let mdFile = try await Task.detached(priority: .utility) { [storage] in
            try storage.loadMarkdownFile(at: url)
        }.value
        try Task.checkCancellation()

        let loaded = Note(
            id: mdFile.noteId,
            body: mdFile.body,
            createdAt: mdFile.createdAt,
            updatedAt: mdFile.updatedAt,
            isEncrypted: false
        )
        cloudOnlyPlainNoteIDs.remove(noteID)
        cloudNoteDownloadStates[noteID] = nil
        if let index = plainNotes.firstIndex(where: { $0.id == noteID }) {
            plainNotes[index] = loaded
        } else {
            plainNotes.append(loaded)
        }
        pendingDownloadCount = cloudOnlyPlainNoteIDs.count
        if pendingDownloadCount == 0 {
            SyncStatusStore.shared.setSaved()
        } else {
            SyncStatusStore.shared.setPendingDownloads(count: pendingDownloadCount)
        }
    }
    #endif

    func initialize() async {
        if managesLibraries {
            await restoreLibraries()
            return
        }
        guard !initializationInProgress else { return }
        guard !needsLocation else {
            state = .error(message: StorageError.locationUnavailable.localizedDescription)
            return
        }
        initializationInProgress = true
        defer { initializationInProgress = false }
        if case .error = state { state = .loading }
        do {
            if vaultId == nil, let googleDriveAccountID, let root = storage.containerURL {
                try await GoogleDriveSyncStore.shared.prepare(accountID: googleDriveAccountID, root: root, fileIO: fileIO)
            }
            let prepared = try await Task.detached(priority: .userInitiated) { [storage] in
                try await Self.prepareIndex(storage: storage, fallbackIndex: NoteIndex(), initializeStorage: true)
            }.value
            noteIndex = prepared.index
            vaultId = identityStore.resolveVaultId(
                containerURL: storage.containerURL,
                index: noteIndex,
                useLegacyIdentity: !(storage is FolderStorage),
                validate: { [weak self] candidate in
                    self?.canDecryptExistingEncryptedNote(withCandidate: candidate) ?? false
                }
            )
            needsKeyExport = settings.needsKeyExportPending
            reportMissingIndexedFiles(prepared.removedMissingFiles)

            let loadedPendingDownloadKeys = await loadAllNotes()
            let pendingDownloadCount = prepared.pendingDownloadKeys.union(loadedPendingDownloadKeys).count
            if case .error = state {
                return
            }
            handlePendingDownloads(pendingDownloadCount)
            state = .ready
            if googleDriveAccountID != nil, let root = storage.containerURL {
                GoogleDriveSyncStore.shared.observeChanges(in: root, vault: self)
            }
            #if os(iOS)
            if namespace.isEmpty { await cleanupAbandonedIPadDrafts() }
            resumeAutomaticCloudDownloads()
            #endif
        } catch {
            state = .error(message: error.localizedDescription)
        }
    }

    nonisolated private static func prepareIndex(
        storage: VaultStorage,
        fallbackIndex: NoteIndex,
        initializeStorage: Bool
    ) async throws -> PreparedIndexResult {
        if initializeStorage {
            try await storage.initializeVault()
        }

        let loadedIndex = try storage.loadIndex()
        var index = loadedIndex ?? fallbackIndex
        let reconciled = try reconcileIndexWithFiles(&index, storage: storage)
        let discovered = try discoverUnindexedMarkdownFiles(in: &index, storage: storage)
        let purged = purgeExpiredTrash(in: &index, storage: storage)
        if loadedIndex == nil || reconciled.changed || discovered.changed || purged {
            try storage.saveIndex(index)
        }
        if discovered.discoveredFileCount > 0 {
            MaintenanceLogStore.shared.record("unindexed_markdown_files_added_to_index", fields: [
                "count": discovered.discoveredFileCount
            ])
        }
        return PreparedIndexResult(
            index: index,
            removedMissingFiles: reconciled.missingFiles,
            pendingDownloadKeys: reconciled.pendingDownloadKeys.union(discovered.pendingDownloadKeys),
            discoveredFileCount: discovered.discoveredFileCount
        )
    }

    nonisolated private static func reconcileIndexWithFiles(_ index: inout NoteIndex, storage: VaultStorage) throws -> ReconciledIndexResult {
        var missingFiles: [String] = []
        var pendingDownloadKeys = Set<String>()
        var survivingEntries: [NoteIndexEntry] = []
        var changed = false
        let preservesTemporarilyMissingFiles = storage is FolderStorage
        var seenFileKeys = Set<String>()
        var seenNoteIds = Set<String>()

        for entry in index.entries {
            guard let url = urlForEntry(entry, storage: storage) else {
                missingFiles.append(entry.fileName)
                changed = true
                continue
            }

            let currentFileKey = fileKey(fileName: entry.fileName, location: entry.location)
            guard seenFileKeys.insert(currentFileKey).inserted else {
                changed = true
                continue
            }

            guard FileManager.default.fileExists(atPath: url.path) else {
                if preservesTemporarilyMissingFiles {
                    pendingDownloadKeys.insert(currentFileKey)
                    if seenNoteIds.insert(entry.noteId).inserted {
                        survivingEntries.append(entry)
                    } else {
                        changed = true
                    }
                    continue
                }
                missingFiles.append(entry.fileName)
                changed = true
                continue
            }

            do {
                let mdFile = try storage.loadMarkdownFile(at: url)
                let actualMode: NoteFileMode = mdFile.isEncrypted ? .encrypted : .plain
                guard seenNoteIds.insert(mdFile.noteId).inserted else {
                    changed = true
                    continue
                }

                let normalizedEntry = NoteIndexEntry(
                    noteId: mdFile.noteId,
                    fileName: entry.fileName,
                    mode: actualMode,
                    location: entry.location,
                    deletedAt: entry.deletedAt,
                    purgeAfter: entry.purgeAfter,
                    originalLocation: entry.originalLocation
                )
                survivingEntries.append(normalizedEntry)
                if mdFile.noteId != entry.noteId || actualMode != entry.mode {
                    changed = true
                }
            } catch StorageError.iCloudDownloadPending {
                pendingDownloadKeys.insert(currentFileKey)
                if seenNoteIds.insert(entry.noteId).inserted {
                    survivingEntries.append(entry)
                } else {
                    changed = true
                }
                continue
            } catch {
                if preservesTemporarilyMissingFiles {
                    pendingDownloadKeys.insert(currentFileKey)
                    if seenNoteIds.insert(entry.noteId).inserted {
                        survivingEntries.append(entry)
                    } else {
                        changed = true
                    }
                    continue
                }
                missingFiles.append(entry.fileName)
                changed = true
                continue
            }
        }

        index.entries = survivingEntries
        return ReconciledIndexResult(
            missingFiles: missingFiles,
            pendingDownloadKeys: pendingDownloadKeys,
            changed: changed
        )
    }

    nonisolated private static func discoverUnindexedMarkdownFiles(
        in index: inout NoteIndex,
        storage: VaultStorage
    ) throws -> DiscoveredIndexResult {
        var entriesById = Dictionary(uniqueKeysWithValues: index.entries.map { ($0.noteId, $0) })
        var indexedFileKeys = Set(index.entries.map { fileKey(fileName: $0.fileName, location: $0.location) })
        var discoveredFileCount = 0
        var pendingDownloadKeys = Set<String>()
        var changed = false

        for location in [NoteFileLocation.notes, .trash] {
            let urls = try storage.listMarkdownFiles(in: location)
            for url in urls {
                let currentFileKey = fileKey(fileName: url.lastPathComponent, location: location)
                guard !indexedFileKeys.contains(currentFileKey) else { continue }

                let mdFile: MarkdownNoteFile
                do {
                    mdFile = try storage.loadMarkdownFile(at: url)
                } catch StorageError.iCloudDownloadPending {
                    pendingDownloadKeys.insert(currentFileKey)
                    continue
                } catch {
                    MaintenanceLogStore.shared.record("unindexed_markdown_file_skipped", fields: [
                        "file": url.lastPathComponent,
                        "location": location.rawValue,
                        "error": error.localizedDescription
                    ])
                    continue
                }

                if let existingEntry = entriesById[mdFile.noteId] {
                    guard let existingURL = urlForEntry(existingEntry, storage: storage),
                          !FileManager.default.fileExists(atPath: existingURL.path) else {
                        MaintenanceLogStore.shared.record("duplicate_note_file_skipped", fields: [
                            "note_id": mdFile.noteId,
                            "file": url.lastPathComponent,
                            "location": location.rawValue
                        ])
                        continue
                    }
                }

                let entry = discoveredIndexEntry(
                    fileName: url.lastPathComponent,
                    location: location,
                    mdFile: mdFile
                )
                index.upsert(entry)
                entriesById[entry.noteId] = entry
                indexedFileKeys.insert(currentFileKey)
                discoveredFileCount += 1
                changed = true
            }
        }

        return DiscoveredIndexResult(
            discoveredFileCount: discoveredFileCount,
            pendingDownloadKeys: pendingDownloadKeys,
            changed: changed
        )
    }

    nonisolated private static func fileKey(fileName: String, location: NoteFileLocation) -> String {
        "\(location.rawValue)/\(fileName)"
    }

    nonisolated private static func discoveredIndexEntry(
        fileName: String,
        location: NoteFileLocation,
        mdFile: MarkdownNoteFile
    ) -> NoteIndexEntry {
        let mode: NoteFileMode = mdFile.isEncrypted ? .encrypted : .plain
        if location == .trash {
            let deletedAt = mdFile.updatedAt
            return NoteIndexEntry(
                noteId: mdFile.noteId,
                fileName: fileName,
                mode: mode,
                location: location,
                deletedAt: deletedAt,
                purgeAfter: deletedAt.addingTimeInterval(30 * 86400),
                originalLocation: .notes
            )
        }

        return NoteIndexEntry(
            noteId: mdFile.noteId,
            fileName: fileName,
            mode: mode,
            location: location
        )
    }

    private func reportMissingIndexedFiles(_ fileNames: [String]) {
        guard !fileNames.isEmpty else { return }
        let preview = fileNames.prefix(3).joined(separator: "、")
        let suffix = fileNames.count > 3 ? " 等 \(fileNames.count) 条" : ""
        lastError = "有笔记文件找不到，相关记录已自动移除：\(preview)\(suffix)"
        MaintenanceLogStore.shared.record("indexed_note_files_missing", fields: [
            "count": fileNames.count,
            "files": fileNames
        ])
    }

    private func recordPendingDownloads(_ count: Int) {
        guard count > 0 else { return }
        MaintenanceLogStore.shared.record("icloud_note_downloads_pending", fields: [
            "count": count
        ])
    }

    private func handlePendingDownloads(_ count: Int) {
        #if os(iOS)
        if isSystemFolder {
            // Keep index-backed placeholders visible immediately, then hydrate
            // every ordinary note body in a bounded background queue.
            pendingDownloadCount = max(count, cloudOnlyPlainNoteIDs.count)
            pendingDownloadRetryTask?.cancel()
            pendingDownloadRetryTask = nil
            if pendingDownloadCount > 0 {
                recordPendingDownloads(pendingDownloadCount)
                SyncStatusStore.shared.setPendingDownloads(count: pendingDownloadCount)
            } else {
                SyncStatusStore.shared.setSaved()
            }
            return
        }
        #endif
        pendingDownloadCount = count
        if count > 0 {
            recordPendingDownloads(count)
            SyncStatusStore.shared.setPendingDownloads(count: count)
            schedulePendingDownloadRetry()
        } else {
            pendingDownloadRetryTask?.cancel()
            pendingDownloadRetryTask = nil
            SyncStatusStore.shared.setSaved()
        }
    }

    private func schedulePendingDownloadRetry() {
        guard isSystemFolder else { return }
        guard pendingDownloadRetryTask == nil else { return }
        pendingDownloadRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.pendingDownloadRetryTask = nil
            }
            await self?.refreshFromStorage()
        }
    }

    @discardableResult
    private func loadAllNotes() async -> Set<String> {
        do {
            let loadedKey: CryptoKit.SymmetricKey?
            #if os(macOS)
            loadedKey = nil
            #else
            if let vId = vaultId,
               let keyMaterial = try? keyStore.loadKey(forVaultId: vId),
               let key = try? keyManager.keyFromBase64(keyMaterial) {
                loadedKey = key
            } else {
                loadedKey = nil
            }
            #endif

            #if os(macOS)
            let preferredMode: NoteFileMode = .plain
            #else
            let preferredMode = settings.preferredNoteMode
            #endif
            let snapshot = try await Task.detached(priority: .userInitiated) { [storage, noteIndex, preferredMode] in
                try Self.loadNotesSnapshot(
                    storage: storage,
                    index: noteIndex,
                    currentKey: loadedKey,
                    preferredMode: preferredMode
                )
            }.value

            currentKey = snapshot.currentKey
            if snapshot.resetPreferredModeToPlain {
                settings.preferredNoteMode = .plain
            }
            plainNotes = snapshot.plainNotes
            decryptedNotes = snapshot.decryptedNotes
            lockedEncryptedNotes = snapshot.lockedEncryptedNotes
            trashNotes = snapshot.trashNotes
            noteIndex = snapshot.noteIndex
            #if os(iOS)
            cloudOnlyPlainNoteIDs = snapshot.cloudOnlyPlainNoteIDs
            #endif
            state = .ready
            MaintenanceLogStore.shared.record("vault_loaded", fields: [
                "plain": plainNotes.count,
                "decrypted": decryptedNotes.count,
                "locked": lockedEncryptedNotes.count,
                "trash": trashNotes.count,
                "pending_downloads": snapshot.pendingDownloadKeys.count,
                "index_entries": noteIndex.entries.count,
                "storage": isSystemFolder ? "folder" : "drive",
                "container": storage.containerURL?.path
            ])
            return snapshot.pendingDownloadKeys
        } catch {
            state = .error(message: error.localizedDescription)
            MaintenanceLogStore.shared.record("vault_load_failed", fields: [
                "error": error.localizedDescription
            ])
            return []
        }
    }

    nonisolated private static func loadNotesSnapshot(
        storage: VaultStorage,
        index: NoteIndex,
        currentKey: CryptoKit.SymmetricKey?,
        preferredMode: NoteFileMode
    ) throws -> LoadedNotesSnapshot {
        let resetPreferredModeToPlain = currentKey == nil && preferredMode == .encrypted
        var plainNotes: [Note] = []
        var decryptedNotes: [Note] = []
        var lockedEncryptedNotes: [EncryptedNoteInfo] = []
        var trashNotes: [TrashNote] = []
        let updatedIndex = index
        var pendingDownloadKeys = Set<String>()
        #if os(iOS)
        let cloudOnlyPlainNoteIDs = Set<String>()
        #endif

        for entry in index.entries {
            guard let url = urlForEntry(entry, storage: storage) else { continue }
            let currentFileKey = fileKey(fileName: entry.fileName, location: entry.location)

            if entry.location == .trash {
                if let trashNote = loadTrashNote(entry: entry, url: url, key: currentKey, storage: storage) {
                    trashNotes.append(trashNote)
                }
                continue
            }

            do {
                let mdFile = try storage.loadMarkdownFile(at: url)
                let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
                let size = attrs[.size] as? Int ?? 0

                if entry.mode == .plain {
                    plainNotes.append(Note(
                        id: mdFile.noteId,
                        body: mdFile.body,
                        createdAt: mdFile.createdAt,
                        updatedAt: mdFile.updatedAt,
                        isEncrypted: false
                    ))
                } else {
                    if let key = currentKey {
                        do {
                            let decryptedBody = try CryptoService.shared.decryptMarkdownBody(mdFile.body, using: key)
                            decryptedNotes.append(Note(
                                id: mdFile.noteId,
                                body: decryptedBody,
                                createdAt: mdFile.createdAt,
                                updatedAt: mdFile.updatedAt,
                                isEncrypted: true
                            ))
                        } catch {
                            lockedEncryptedNotes.append(EncryptedNoteInfo(
                                id: mdFile.noteId,
                                url: url,
                                title: title(for: entry, mdFile: mdFile),
                                ciphertextPreview: String(mdFile.body.prefix(50)),
                                fileSize: size,
                                createdAt: mdFile.createdAt,
                                updatedAt: mdFile.updatedAt
                            ))
                        }
                    } else {
                        lockedEncryptedNotes.append(EncryptedNoteInfo(
                            id: mdFile.noteId,
                            url: url,
                            title: title(for: entry, mdFile: mdFile),
                            ciphertextPreview: String(mdFile.body.prefix(50)),
                            fileSize: size,
                            createdAt: mdFile.createdAt,
                            updatedAt: mdFile.updatedAt
                        ))
                    }
                }
            } catch StorageError.iCloudDownloadPending {
                pendingDownloadKeys.insert(currentFileKey)
                continue
            } catch {
                continue
            }
        }

        plainNotes.sort { $0.updatedAt > $1.updatedAt }
        decryptedNotes.sort { $0.updatedAt > $1.updatedAt }
        trashNotes.sort { $0.deletedAt > $1.deletedAt }

        #if os(iOS)
        return LoadedNotesSnapshot(
            currentKey: currentKey,
            resetPreferredModeToPlain: resetPreferredModeToPlain,
            plainNotes: plainNotes,
            decryptedNotes: decryptedNotes,
            lockedEncryptedNotes: lockedEncryptedNotes,
            trashNotes: trashNotes,
            noteIndex: updatedIndex,
            pendingDownloadKeys: pendingDownloadKeys,
            cloudOnlyPlainNoteIDs: cloudOnlyPlainNoteIDs
        )
        #else
        return LoadedNotesSnapshot(
            currentKey: currentKey,
            resetPreferredModeToPlain: resetPreferredModeToPlain,
            plainNotes: plainNotes,
            decryptedNotes: decryptedNotes,
            lockedEncryptedNotes: lockedEncryptedNotes,
            trashNotes: trashNotes,
            noteIndex: updatedIndex,
            pendingDownloadKeys: pendingDownloadKeys
        )
        #endif
    }

    nonisolated private static func urlForEntry(_ entry: NoteIndexEntry, storage: VaultStorage) -> URL? {
        guard let container = storage.containerURL else { return nil }
        return entry.location == .notes
            ? container.appendingPathComponent(entry.fileName)
            : container.appendingPathComponent(entry.location.rawValue).appendingPathComponent(entry.fileName)
    }

    nonisolated private static func urlForFileName(_ fileName: String, location: NoteFileLocation = .notes, storage: VaultStorage) -> URL? {
        guard let container = storage.containerURL else { return nil }
        return location == .notes
            ? container.appendingPathComponent(fileName)
            : container.appendingPathComponent(location.rawValue).appendingPathComponent(fileName)
    }

    nonisolated private static func cloneAttachmentDirectory(
        fromNoteId sourceNoteId: String,
        toNoteId destinationNoteId: String,
        source: VaultStorage,
        destination: VaultStorage
    ) throws {
        guard let sourceDirectory = source.attachmentDirectoryURL(for: sourceNoteId, location: .notes),
              FileManager.default.fileExists(atPath: sourceDirectory.path) else {
            return
        }
        guard let destinationDirectory = destination.attachmentDirectoryURL(for: destinationNoteId, location: .notes) else {
            throw StorageError.locationUnavailable
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationDirectory.path) {
            try fm.removeItem(at: destinationDirectory)
        }
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let manifest = try source.loadAttachmentManifest(for: sourceNoteId, location: .notes)
        for attachment in manifest.attachments {
            guard let sourceURL = source.attachmentFileURL(
                for: sourceNoteId,
                fileName: attachment.fileName,
                location: .notes
            ),
            let destinationURL = destination.attachmentFileURL(
                for: destinationNoteId,
                fileName: attachment.fileName,
                location: .notes
            ),
            fm.fileExists(atPath: sourceURL.path) else {
                throw AttachmentError.attachmentMissing
            }
            try source.ensureAttachmentFileIsReadable(at: sourceURL)
            try fm.copyItem(at: sourceURL, to: destinationURL)
        }

        let copiedManifest = NoteAttachmentManifest(
            noteId: destinationNoteId,
            attachments: manifest.attachments,
            tombstones: manifest.tombstones
        )
        try destination.saveAttachmentManifest(copiedManifest, for: destinationNoteId, location: .notes)
    }

    nonisolated private func exportAttachmentDirectory(
        for noteId: String,
        to destinationDirectory: URL,
        storage: VaultStorage
    ) throws {
        let manifest = try storage.loadAttachmentManifest(for: noteId, location: .notes)
        guard !manifest.attachments.isEmpty else { return }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        var usedNames = Set<String>()
        var exportedAttachments: [NoteAttachment] = []
        for (index, attachment) in manifest.attachments.enumerated() {
            guard let source = storage.attachmentFileURL(
                for: noteId,
                fileName: attachment.fileName,
                location: .notes
            ),
            fm.fileExists(atPath: source.path) else { continue }
            try storage.ensureAttachmentFileIsReadable(at: source)

            var name = URL(fileURLWithPath: attachment.originalFileName).lastPathComponent
            if name.isEmpty { name = attachment.fileName }
            var candidate = String(format: "%03d-%@", index + 1, name)
            let base = URL(fileURLWithPath: candidate).deletingPathExtension().lastPathComponent
            let ext = URL(fileURLWithPath: candidate).pathExtension
            var suffix = 2
            while usedNames.contains(candidate) {
                candidate = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
                suffix += 1
            }
            usedNames.insert(candidate)
            try fm.copyItem(at: source, to: destinationDirectory.appendingPathComponent(candidate))
            exportedAttachments.append(NoteAttachment(
                id: attachment.id,
                fileName: candidate,
                originalFileName: attachment.originalFileName,
                contentType: attachment.contentType,
                createdAt: attachment.createdAt,
                order: attachment.order,
                byteCount: attachment.byteCount,
                pixelWidth: attachment.pixelWidth,
                pixelHeight: attachment.pixelHeight,
                sha256: attachment.sha256,
                encryptionMode: attachment.encryptionMode,
                encryptionVersion: attachment.encryptionVersion
            ))
        }

        let manifestURL = destinationDirectory.appendingPathComponent("manifest.json")
        let exportedManifest = NoteAttachmentManifest(
            noteId: manifest.noteId,
            attachments: exportedAttachments,
            tombstones: manifest.tombstones,
            version: manifest.version
        )
        let data = try JSONEncoder.default.encode(exportedManifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    nonisolated private static func uniqueFileName(
        for body: String,
        location: NoteFileLocation = .notes,
        storage: VaultStorage,
        currentFileName: String? = nil
    ) -> String {
        let title = NoteTitleFormatter.displayTitle(from: body)
        return uniqueFileName(
            forTitle: title,
            location: location,
            storage: storage,
            currentFileName: currentFileName,
            limitsLength: !NoteTitleFormatter.firstNonEmptyLineIsMarkdownHeading(in: body)
        )
    }

    nonisolated private static func uniqueFileName(
        forTitle title: String,
        location: NoteFileLocation = .notes,
        storage: VaultStorage,
        currentFileName: String? = nil,
        limitsLength: Bool = true
    ) -> String {
        let baseName = NoteTitleFormatter.fileBaseName(forTitle: title, limitsLength: limitsLength)
        let fm = FileManager.default
        var suffix = 1

        while true {
            let fileName = suffix == 1 ? "\(baseName).md" : "\(baseName)（\(suffix)）.md"
            if fileName == currentFileName {
                return fileName
            }

            guard let url = urlForFileName(fileName, location: location, storage: storage) else {
                return fileName
            }

            if !fm.fileExists(atPath: url.path) {
                return fileName
            }

            suffix += 1
        }
    }

    #if os(macOS)
    // ID-based filenames identify the file, not the title chosen by the user.
    nonisolated private static func hasIDFileName(_ entry: NoteIndexEntry) -> Bool {
        entry.fileName.caseInsensitiveCompare("\(entry.noteId).md") == .orderedSame
    }
    #endif

    nonisolated private static func title(for entry: NoteIndexEntry, mdFile: MarkdownNoteFile?) -> String {
        #if os(macOS)
        if hasIDFileName(entry) {
            if let title = stableExistingTitle(for: entry, mdFile: mdFile) { return title }
            return entry.mode == .encrypted ? "加密笔记" : NoteTitleFormatter.displayTitle(from: mdFile?.body ?? "")
        }
        #endif
        if entry.location == .notes {
            return NoteTitleFormatter.displayTitle(fromFileName: entry.fileName, emptyTitle: "加密笔记")
        }

        if let title = mdFile?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return NoteTitleFormatter.displayTitle(fromFileName: entry.fileName, emptyTitle: "加密笔记")
    }

    nonisolated private static func title(for body: String) -> String? {
        let title = NoteTitleFormatter.displayTitle(from: body, emptyTitle: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    nonisolated private static func stableExistingTitle(for entry: NoteIndexEntry, mdFile: MarkdownNoteFile?) -> String? {
        #if os(macOS)
        if hasIDFileName(entry) {
            guard let title = mdFile?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, title != NoteTitleFormatter.emptyTitle,
                  title.caseInsensitiveCompare(entry.noteId) != .orderedSame else { return nil }
            return title
        }
        #endif
        if let title = mdFile?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           title != NoteTitleFormatter.emptyTitle {
            return title
        }

        let fileTitle = NoteTitleFormatter.displayTitle(fromFileName: entry.fileName, emptyTitle: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !fileTitle.isEmpty, fileTitle != NoteTitleFormatter.emptyTitle {
            return fileTitle
        }

        return nil
    }

    nonisolated private static func loadTrashNote(entry: NoteIndexEntry, url: URL, key: SymmetricKey?, storage: VaultStorage) -> TrashNote? {
        guard let mdFile = try? storage.loadMarkdownFile(at: url) else { return nil }

        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = attrs[.size] as? Int ?? 0

        let body: String?
        let preview: String?

        if entry.mode == .plain {
            body = mdFile.body
            preview = nil
        } else {
            if let k = key, let decrypted = try? CryptoService.shared.decryptMarkdownBody(mdFile.body, using: k) {
                body = decrypted
                preview = nil
            } else {
                body = nil
                preview = String(mdFile.body.prefix(50))
            }
        }

        let deletedAt = entry.deletedAt ?? mdFile.updatedAt
        let purgeAfter = entry.purgeAfter ?? deletedAt.addingTimeInterval(30 * 86400)

        return TrashNote(
            id: entry.noteId,
            isEncrypted: entry.mode == .encrypted,
            createdAt: mdFile.createdAt,
            updatedAt: mdFile.updatedAt,
            deletedAt: deletedAt,
            purgeAfter: purgeAfter,
            url: url,
            title: title(for: entry, mdFile: mdFile),
            body: body,
            ciphertextPreview: preview,
            fileSize: size
        )
    }

    private func currentEncryptionKey() throws -> CryptoKit.SymmetricKey {
        #if DEBUG
        if let currentKey {
            return currentKey
        }
        #endif
        #if os(macOS)
        return try loadConfiguredKeyFile()
        #else
        if let currentKey {
            return currentKey
        }
        do {
            let key = try loadStoredIOSKey()
            currentKey = key
            return key
        } catch KeychainError.notFound {
            throw VaultError.keyNotLoaded
        }
        #endif
    }

    #if os(macOS)
    /// Loads encrypted note bodies for an authorized CLI request without changing
    /// the UI's locked/decrypted note state.
    func encryptedNotesForCLI() throws -> [Note] {
        if managesLibraries {
            return try libraries.values.flatMap { child in try child.encryptedNotesForCLI().map(child.scoped) }
        }
        let key = try currentEncryptionKey()
        return try noteIndex.entries.compactMap { entry in
            guard entry.mode == .encrypted, entry.location == .notes else {
                return nil
            }
            guard let url = Self.urlForEntry(entry, storage: storage) else {
                throw StorageError.fileNotFound
            }
            let file = try storage.loadMarkdownFile(at: url)
            let body = try cryptoService.decryptMarkdownBody(file.body, using: key)
            return Note(
                id: entry.noteId,
                body: body,
                createdAt: file.createdAt,
                updatedAt: file.updatedAt,
                isEncrypted: true
            )
        }
    }
    #endif

    #if os(macOS)
    private func loadConfiguredKeyFile() throws -> CryptoKit.SymmetricKey {
        guard let reference = settings.vaultKeyFileReference else {
            throw CryptoError.keyNotFound
        }
        let resolved = try settings.resolveVaultKeyFileURL()
        guard Self.normalizedPath(resolved.url) == Self.normalizedPath(URL(fileURLWithPath: reference.displayPath)) else {
            throw VaultKeyFileError.fileMoved
        }
        if resolved.isStale {
            throw VaultKeyFileError.fileMoved
        }
        let loaded = try loadKey(from: resolved.url)
        if let expectedKeyId = reference.keyId, expectedKeyId != loaded.vaultKey.keyId {
            throw VaultKeyFileError.keyReplaced
        }
        if let expectedFingerprint = reference.keyFingerprint, expectedFingerprint != loaded.fingerprint {
            throw VaultKeyFileError.keyReplaced
        }
        try validateKeyAgainstExistingEncryptedNote(loaded.key)
        if reference.keyId == nil || reference.keyFingerprint == nil {
            try settings.saveVaultKeyFileReference(
                for: resolved.url,
                keyId: loaded.vaultKey.keyId,
                keyFingerprint: loaded.fingerprint
            )
        }
        return loaded.key
    }

    private struct LoadedKeyFile {
        let vaultKey: VaultKey
        let key: CryptoKit.SymmetricKey
        let fingerprint: String
    }

    private func loadKey(from url: URL) throws -> LoadedKeyFile {
        try validateKeyFileExtension(url)
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VaultKeyFileError.fileMissing
        }
        try requestICloudKeyDownloadIfNeeded(at: url)

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VaultKeyFileError.permissionDenied
        }

        let vaultKey: VaultKey
        do {
            vaultKey = try JSONDecoder.default.decode(VaultKey.self, from: data)
        } catch {
            throw VaultKeyFileError.invalidFile
        }

        guard keyManager.validateVaultKey(vaultKey) else {
            throw VaultKeyFileError.invalidFile
        }

        do {
            return LoadedKeyFile(
                vaultKey: vaultKey,
                key: try keyManager.extractKey(vaultKey),
                fingerprint: try keyManager.keyFingerprint(vaultKey)
            )
        } catch {
            throw VaultKeyFileError.invalidFile
        }
    }

    nonisolated private static func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func validateKeyFileExtension(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "snkey" else {
            throw VaultKeyFileError.unsupportedFileExtension
        }
    }

    private func requestICloudKeyDownloadIfNeeded(at url: URL) throws {
        let resourceKeys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let values = try? url.resourceValues(forKeys: resourceKeys),
              values.isUbiquitousItem == true else {
            return
        }

        let status = values.ubiquitousItemDownloadingStatus
        if status == .current || status == .downloaded {
            return
        }

        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            MaintenanceLogStore.shared.record("vault_key_icloud_download_requested", fields: [
                "file": url.lastPathComponent
            ])
        } catch {
            MaintenanceLogStore.shared.record("vault_key_icloud_download_request_failed", fields: [
                "file": url.lastPathComponent,
                "error": error.localizedDescription
            ])
        }

        throw VaultKeyFileError.keyDownloadPending
    }

    private func validateKeyAgainstExistingEncryptedNote(_ key: CryptoKit.SymmetricKey) throws {
        for entry in noteIndex.entries where entry.mode == .encrypted {
            guard let url = Self.urlForEntry(entry, storage: storage),
                  FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            let mdFile: MarkdownNoteFile
            do {
                mdFile = try storage.loadMarkdownFile(at: url)
            } catch StorageError.iCloudDownloadPending {
                // Validate against another readable note; a cloud download says
                // nothing about whether the configured key matches this vault.
                continue
            }
            do {
                _ = try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
            } catch {
                throw VaultKeyFileError.keyMismatch
            }
            return
        }
    }

    func createKeyFile(at url: URL) async throws {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            defer { publishLibraries() }
            return try await child.createKeyFile(at: url)
        }
        guard settings.vaultKeyFileReference == nil else {
            throw VaultKeyFileError.keyAlreadyConfigured
        }
        guard !hasEncryptedEntries else {
            throw VaultKeyFileError.encryptedNotesExist
        }
        try validateKeyFileExtension(url)

        let key = keyManager.generateKey()
        let vaultKey = keyManager.generateVaultKey(key: key)
        let data = try JSONEncoder.default.encode(vaultKey)
        try data.write(to: url, options: .atomic)
        try settings.saveVaultKeyFileReference(
            for: url,
            keyId: vaultKey.keyId,
            keyFingerprint: keyManager.keyFingerprint(vaultKey)
        )
        currentKey = nil
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .encrypted
    }
    #endif

    func openEncryptedNote(_ info: EncryptedNoteInfo) async throws -> Note {
        if managesLibraries {
            let (child, id) = try owner(info.id)
            defer { publishLibraries() }
            return child.scoped(try await child.openEncryptedNote(info.identified(by: id)))
        }
        let key = try currentEncryptionKey()
        let url = info.url
        let mdFile = try await fileIO.perform { [storage] in try storage.loadMarkdownFile(at: url) }
        let decryptedBody: String
        do {
            decryptedBody = try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
        } catch {
            throw VaultKeyFileError.keyMismatch
        }

        let note = Note(
            id: mdFile.noteId,
            body: decryptedBody,
            createdAt: mdFile.createdAt,
            updatedAt: mdFile.updatedAt,
            isEncrypted: true
        )
        lockedEncryptedNotes.removeAll { $0.id == info.id }
        if let index = decryptedNotes.firstIndex(where: { $0.id == note.id }) {
            decryptedNotes[index] = note
        } else {
            decryptedNotes.insert(note, at: 0)
        }
        return note
    }

    @discardableResult
    func decryptNotePermanently(_ note: Note) async throws -> Note {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return child.scoped(try await child.decryptNotePermanently(note.identified(by: id)))
        }
        guard let entry = noteIndex.entry(for: note.id),
              entry.mode == .encrypted,
              let url = Self.urlForEntry(entry, storage: storage) else {
            throw StorageError.fileNotFound
        }

        let key = try currentEncryptionKey()
        let mdFile = try storage.loadMarkdownFile(at: url)
        let decryptedBody: String
        do {
            decryptedBody = try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
        } catch {
            throw VaultKeyFileError.keyMismatch
        }

        return try await saveReadableNote(
            Note(
                id: mdFile.noteId,
                body: decryptedBody,
                createdAt: mdFile.createdAt,
                updatedAt: mdFile.updatedAt,
                isEncrypted: true
            ),
            body: decryptedBody,
            mode: .plain,
            sourceUpdatedAt: note.updatedAt
        ).note
    }

    func permanentlyDeleteAllEncryptedNotes() async throws -> Int {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            guard libraries.count == 1 else { throw SelectionError.unavailable("请仅启用要管理密钥的笔记库。") }
            defer { publishLibraries() }
            return try await child.permanentlyDeleteAllEncryptedNotes()
        }
        let encryptedEntries = noteIndex.entries.filter { $0.mode == .encrypted }
        for entry in encryptedEntries {
            if let url = Self.urlForEntry(entry, storage: storage) {
                try? storage.permanentlyDeleteFile(at: url)
            }
            noteIndex.removeEntry(for: entry.noteId)
        }
        try storage.saveIndex(noteIndex)
        try clearLoadedKeyReference()
        decryptedNotes.removeAll()
        lockedEncryptedNotes.removeAll()
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .plain
        return encryptedEntries.count
    }

    func decryptAllEncryptedNotesAndRemoveKey() async throws -> Int {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            guard libraries.count == 1 else { throw SelectionError.unavailable("请仅启用要管理密钥的笔记库。") }
            defer { publishLibraries() }
            return try await child.decryptAllEncryptedNotesAndRemoveKey()
        }
        let result = try preflightDecryptEncryptedNotes()
        let decrypted = result.notes
        for item in decrypted {
            try convertEncryptedEntryToPlain(item.entry, mdFile: item.mdFile, decryptedBody: item.body)
        }
        try storage.saveIndex(noteIndex)
        // A temporarily missing iCloud file must never cause its key to be removed.
        // Keep its index entry so the operation can finish after synchronization.
        if result.unavailableCount > 0 {
            let snapshot = try Self.loadNotesSnapshot(
                storage: storage, index: noteIndex, currentKey: currentKey, preferredMode: .plain
            )
            plainNotes = snapshot.plainNotes
            decryptedNotes = snapshot.decryptedNotes
            lockedEncryptedNotes = snapshot.lockedEncryptedNotes
            trashNotes = snapshot.trashNotes
            throw EncryptedNoteConversionError.filesUnavailable(
                remaining: result.unavailableCount,
                converted: decrypted.count
            )
        }
        try clearLoadedKeyReference()
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .plain
        return decrypted.count
    }

    func exportPlaintextEncryptedNotesAndRemoveLocalNotes(to destinationURL: URL? = nil) async throws -> (url: URL, exportedCount: Int) {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            guard libraries.count == 1 else { throw SelectionError.unavailable("请仅启用要管理密钥的笔记库。") }
            defer { publishLibraries() }
            return try await child.exportPlaintextEncryptedNotesAndRemoveLocalNotes(to: destinationURL)
        }
        let decrypted = try preflightDecryptAllEncryptedNotes()
        let export = try exportPlaintextNotes(decrypted, to: destinationURL)

        for item in decrypted {
            if let url = Self.urlForEntry(item.entry, storage: storage) {
                try? storage.permanentlyDeleteFile(at: url)
            }
            noteIndex.removeEntry(for: item.entry.noteId)
        }
        try storage.saveIndex(noteIndex)
        try clearLoadedKeyReference()
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .plain
        return export
    }

    private struct DecryptedEncryptedNote {
        let entry: NoteIndexEntry
        let mdFile: MarkdownNoteFile
        let body: String
    }

    private func preflightDecryptAllEncryptedNotes() throws -> [DecryptedEncryptedNote] {
        let result = try preflightDecryptEncryptedNotes()
        guard result.unavailableCount == 0 else {
            throw EncryptedNoteConversionError.filesUnavailable(remaining: result.unavailableCount, converted: 0)
        }
        return result.notes
    }

    private func preflightDecryptEncryptedNotes() throws -> (notes: [DecryptedEncryptedNote], unavailableCount: Int) {
        let key = try currentEncryptionKey()
        var index = noteIndex
        // Resolve files renamed or moved by another device before using stale paths.
        // Unlike normal reconciliation, retain missing entries until they are readable.
        if index.entries.contains(where: { entry in
            guard entry.mode == .encrypted else { return false }
            guard let url = Self.urlForEntry(entry, storage: storage) else { return true }
            return !FileManager.default.fileExists(atPath: url.path)
        }) {
            _ = try Self.discoverUnindexedMarkdownFiles(in: &index, storage: storage)
        }
        var decrypted: [DecryptedEncryptedNote] = []
        var unavailableCount = 0
        // Include newly discovered encrypted files before removing their key too.
        let originalIDs = Set(noteIndex.entries.filter { $0.mode == .encrypted }.map(\.noteId))
        for discovered in index.entries where discovered.mode == .encrypted || originalIDs.contains(discovered.noteId) {
            var entry = discovered
            if let original = noteIndex.entry(for: discovered.noteId), original.location == discovered.location {
                entry = NoteIndexEntry(
                    noteId: discovered.noteId, fileName: discovered.fileName, mode: discovered.mode,
                    location: discovered.location, deletedAt: original.deletedAt,
                    purgeAfter: original.purgeAfter, originalLocation: original.originalLocation
                )
            }
            guard let url = Self.urlForEntry(entry, storage: storage) else {
                throw StorageError.locationUnavailable
            }
            let mdFile: MarkdownNoteFile
            do {
                mdFile = try storage.loadMarkdownFile(at: url)
            } catch StorageError.fileNotFound {
                unavailableCount += 1
                continue
            } catch StorageError.iCloudDownloadPending {
                unavailableCount += 1
                continue
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                unavailableCount += 1
                continue
            }
            guard mdFile.noteId == entry.noteId else {
                // Never overwrite a different note that now occupies an old path.
                throw StorageError.invalidData
            }
            let body: String
            do {
                body = mdFile.isEncrypted
                    ? try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
                    : mdFile.body
            } catch {
                throw VaultKeyFileError.keyMismatch
            }
            decrypted.append(DecryptedEncryptedNote(entry: entry, mdFile: mdFile, body: body))
        }
        return (decrypted, unavailableCount)
    }

    private func convertEncryptedEntryToPlain(_ entry: NoteIndexEntry, mdFile: MarkdownNoteFile, decryptedBody: String) throws {
        guard let currentURL = Self.urlForEntry(entry, storage: storage) else {
            throw StorageError.fileNotFound
        }
        let newFileName = Self.uniqueFileName(
            for: decryptedBody,
            location: entry.location,
            storage: storage,
            currentFileName: entry.fileName
        )
        guard let targetURL = Self.urlForFileName(newFileName, location: entry.location, storage: storage) else {
            throw StorageError.locationUnavailable
        }

        let plainFile = MarkdownNoteFile(
            noteId: mdFile.noteId,
            createdAt: mdFile.createdAt,
            updatedAt: Date(),
            title: Self.title(for: decryptedBody),
            body: decryptedBody
        )
        try storage.saveMarkdownFile(plainFile, at: targetURL)
        if currentURL != targetURL && FileManager.default.fileExists(atPath: currentURL.path) {
            try? storage.permanentlyDeleteFile(at: currentURL)
        }
        noteIndex.upsert(NoteIndexEntry(
            noteId: entry.noteId,
            fileName: newFileName,
            mode: .plain,
            location: entry.location,
            deletedAt: entry.deletedAt,
            purgeAfter: entry.purgeAfter,
            originalLocation: entry.originalLocation
        ))
    }

    private func exportPlaintextNotes(_ notes: [DecryptedEncryptedNote], to destinationURL: URL? = nil) throws -> (url: URL, exportedCount: Int) {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateStr = dateFormatter.string(from: Date())
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal Note-解密笔记-\(dateStr)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        for (index, item) in notes.enumerated() {
            let safeIndex = String(format: "%03d", index + 1)
            let fileName = "\(safeIndex)-\(NoteTitleFormatter.fileName(for: item.body))"
            let fileURL = tmpDir.appendingPathComponent(fileName)
            let mdFile = MarkdownNoteFile(
                noteId: item.mdFile.noteId,
                createdAt: item.mdFile.createdAt,
                updatedAt: item.mdFile.updatedAt,
                title: Self.title(for: item.body),
                body: item.body
            )
            try mdFile.render().write(to: fileURL, options: .atomic)
        }

        let zipURL = destinationURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal Note-解密笔记-\(dateStr).zip")
        try? FileManager.default.removeItem(at: zipURL)
        try ZipUtility.createZip(from: tmpDir, to: zipURL)
        try? FileManager.default.removeItem(at: tmpDir)
        return (zipURL, notes.count)
    }

    private func clearLoadedKeyReference() throws {
        #if os(macOS)
        settings.clearVaultKeyFileReference()
        currentKey = nil
        #else
        if let vId = vaultId {
            try keyStore.deleteKey(forVaultId: vId)
        }
        currentKey = nil
        #endif
    }

    func createKey() async throws {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            defer { publishLibraries() }
            return try await child.createKey()
        }
        #if os(macOS)
        throw CryptoError.keyNotFound
        #else
        guard !hasEncryptedEntries else {
            throw VaultKeyFileError.encryptedNotesExist
        }
        guard let vId = vaultId else { throw VaultError.notReady }

        let key = keyManager.generateKey()
        let vaultKey = keyManager.generateVaultKey(key: key)
        try keyStore.saveKey(
            vaultKey.keyMaterial,
            forVaultId: vId,
            keyId: vaultKey.keyId,
            keyFingerprint: try keyManager.keyFingerprint(vaultKey)
        )
        currentKey = key

        await reloadAllNotes(keyReloadMode: .explicit(key))

        needsKeyExport = true
        settings.preferredNoteMode = .encrypted
        #endif
    }

    func importKeyFile(from url: URL) async throws -> Bool {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            defer { publishLibraries() }
            return try await child.importKeyFile(from: url)
        }
        #if os(macOS)
        let loaded = try loadKey(from: url)
        try validateKeyAgainstExistingEncryptedNote(loaded.key)
        try settings.saveVaultKeyFileReference(
            for: url,
            keyId: loaded.vaultKey.keyId,
            keyFingerprint: loaded.fingerprint
        )
        currentKey = nil
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .encrypted
        return true
        #else
        guard let vId = vaultId else { throw VaultError.notReady }
        guard url.pathExtension.lowercased() == "snkey" else {
            throw VaultKeyFileError.unsupportedFileExtension
        }

        let hasSecurityScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        try requestSelectedKeyDownloadIfNeeded(at: url)

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VaultKeyFileError.permissionDenied
        }

        let vaultKey: VaultKey
        do {
            vaultKey = try JSONDecoder.default.decode(VaultKey.self, from: data)
        } catch {
            throw VaultKeyFileError.invalidFile
        }

        guard keyManager.validateVaultKey(vaultKey) else {
            throw VaultKeyFileError.invalidFile
        }

        let key: CryptoKit.SymmetricKey
        do {
            key = try keyManager.extractKey(vaultKey)
        } catch {
            throw VaultKeyFileError.invalidFile
        }
        try validateIOSKeyAgainstExistingEncryptedNote(key)

        try keyStore.saveKey(
            vaultKey.keyMaterial,
            forVaultId: vId,
            keyId: vaultKey.keyId,
            keyFingerprint: try keyManager.keyFingerprint(vaultKey)
        )
        currentKey = key

        await reloadAllNotes(keyReloadMode: .explicit(key))

        settings.preferredNoteMode = .encrypted
        return true
        #endif
    }

    func unloadKey() async throws {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            guard libraries.count == 1 else { throw SelectionError.unavailable("请仅启用要管理密钥的笔记库。") }
            defer { publishLibraries() }
            return try await child.unloadKey()
        }
        #if os(macOS)
        guard !hasEncryptedEntries else {
            throw VaultKeyFileError.encryptedNotesExist
        }
        settings.clearVaultKeyFileReference()
        currentKey = nil
        decryptedNotes = []
        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .plain
        if let tag = selectedTag, !allTags.contains(where: { $0.tag == tag }) {
            selectedTag = nil
        }
        #else
        guard !hasEncryptedEntries else {
            throw VaultKeyFileError.encryptedNotesExist
        }
        guard let vId = vaultId else { return }
        try keyStore.deleteKey(forVaultId: vId)
        currentKey = nil
        decryptedNotes = []

        await reloadAllNotes(keyReloadMode: .explicit(nil))
        settings.preferredNoteMode = .plain

        if let tag = selectedTag, !allTags.contains(where: { $0.tag == tag }) {
            selectedTag = nil
        }
        #endif
    }

    private var hasEncryptedEntries: Bool {
        noteIndex.entries.contains { $0.mode == .encrypted }
    }

    #if os(iOS)
    /// Non-destructive session lock: forget the in-memory key and re-project encrypted
    /// notes to "locked", leaving the Keychain key intact (P0-4). Reverse of `unlockSession()`.
    func lockSession() async {
        if managesLibraries {
            defer { publishLibraries() }
            for child in libraries.values { await child.lockSession() }
            return
        }
        currentKey = nil
        decryptedNotes = []
        await reloadAllNotes(keyReloadMode: .explicit(nil))
    }

    /// Reload the key from the Keychain and decrypt the vault again.
    func unlockSession() async throws {
        if managesLibraries {
            defer { publishLibraries() }
            for child in libraries.values where child.isKeyLoaded { try await child.unlockSession() }
            return
        }
        let key = try loadStoredIOSKey()
        currentKey = key
        await reloadAllNotes(keyReloadMode: .explicit(key))
    }
    #endif

    #if os(iOS)
    private func loadStoredIOSKey() throws -> CryptoKit.SymmetricKey {
        guard let vId = vaultId else { throw KeychainError.notFound }
        let keyMaterial = try keyStore.loadKey(forVaultId: vId)
        let key = try keyManager.keyFromBase64(keyMaterial)
        let fingerprint = try keyManager.keyMaterialFingerprint(keyMaterial)

        if let storedFingerprint = keyStore.loadKeyFingerprint(forVaultId: vId),
           storedFingerprint != fingerprint {
            throw VaultKeyFileError.keyReplaced
        }

        if keyStore.loadKeyFingerprint(forVaultId: vId) == nil {
            try? keyStore.saveKeyMetadata(
                keyId: keyStore.loadKeyId(forVaultId: vId),
                keyFingerprint: fingerprint,
                forVaultId: vId
            )
        }

        try validateIOSKeyAgainstExistingEncryptedNote(key)
        return key
    }

    private func validateIOSKeyAgainstExistingEncryptedNote(_ key: CryptoKit.SymmetricKey) throws {
        for entry in noteIndex.entries where entry.mode == .encrypted {
            guard let url = Self.urlForEntry(entry, storage: storage),
                  FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            let mdFile = try storage.loadMarkdownFile(at: url)
            do {
                _ = try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
            } catch {
                throw VaultKeyFileError.keyMismatch
            }
            return
        }
    }
    #endif

    /// Whether the Keychain key stored under `candidate` decrypts an existing
    /// encrypted note. Used by `VaultIdentityStore` to validate a legacy vault id
    /// before adopting it. Cross-platform signature; only iOS can validate.
    private func canDecryptExistingEncryptedNote(withCandidate candidate: String) -> Bool {
        #if os(iOS)
        guard let keyMaterial = try? keyStore.loadKey(forVaultId: candidate),
              let key = try? keyManager.keyFromBase64(keyMaterial) else {
            return false
        }
        do {
            try validateIOSKeyAgainstExistingEncryptedNote(key)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    func resetKey() async throws {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            guard libraries.count == 1 else { throw SelectionError.unavailable("请仅启用要管理密钥的笔记库。") }
            defer { publishLibraries() }
            return try await child.resetKey()
        }
        guard let vId = vaultId else { throw VaultError.notReady }

        try keyStore.deleteKey(forVaultId: vId)

        let encEntries = noteIndex.entries.filter { $0.mode == .encrypted }
        for entry in encEntries {
            if let url = Self.urlForEntry(entry, storage: storage) {
                try? storage.permanentlyDeleteFile(at: url)
            }
            noteIndex.removeEntry(for: entry.noteId)
        }
        try storage.saveIndex(noteIndex)

        let key = keyManager.generateKey()
        let vaultKey = keyManager.generateVaultKey(key: key)
        try keyStore.saveKey(
            vaultKey.keyMaterial,
            forVaultId: vId,
            keyId: vaultKey.keyId,
            keyFingerprint: try keyManager.keyFingerprint(vaultKey)
        )
        currentKey = key

        await reloadAllNotes(keyReloadMode: .explicit(key))

        needsKeyExport = true
        settings.preferredNoteMode = .encrypted
    }

    private func reloadAllNotes(keyReloadMode: KeyReloadMode = .keychain) async {
        do {
            let prepared = try await Task.detached(priority: .userInitiated) { [storage, noteIndex] in
                try await Self.prepareIndex(storage: storage, fallbackIndex: noteIndex, initializeStorage: false)
            }.value
            noteIndex = prepared.index
            reportMissingIndexedFiles(prepared.removedMissingFiles)

            let loadedKey: CryptoKit.SymmetricKey?
            switch keyReloadMode {
            case .keychain:
            #if os(macOS)
            loadedKey = nil
            #else
            loadedKey = try? loadStoredIOSKey()
            #endif
            case .explicit(let key):
                loadedKey = key
            }

            #if os(macOS)
            let preferredMode: NoteFileMode = .plain
            #else
            let preferredMode = settings.preferredNoteMode
            #endif
            let snapshot = try await Task.detached(priority: .userInitiated) { [storage, noteIndex, preferredMode] in
                try Self.loadNotesSnapshot(
                    storage: storage,
                    index: noteIndex,
                    currentKey: loadedKey,
                    preferredMode: preferredMode
                )
            }.value

            currentKey = snapshot.currentKey
            plainNotes = snapshot.plainNotes
            decryptedNotes = snapshot.decryptedNotes
            lockedEncryptedNotes = snapshot.lockedEncryptedNotes
            trashNotes = snapshot.trashNotes
            noteIndex = snapshot.noteIndex
            #if os(iOS)
            cloudOnlyPlainNoteIDs = snapshot.cloudOnlyPlainNoteIDs
            cloudNoteDownloadStates = cloudNoteDownloadStates.filter { cloudOnlyPlainNoteIDs.contains($0.key) }
            #endif
            handlePendingDownloads(prepared.pendingDownloadKeys.union(snapshot.pendingDownloadKeys).count)
        } catch {
            state = .error(message: error.localizedDescription)
            pendingDownloadRetryTask?.cancel()
            pendingDownloadRetryTask = nil
            pendingDownloadCount = 0
        }
    }

    #if os(macOS)
    func retryLoadingNotes() async {
        guard case .error = state else { return }
        pendingDownloadRetryTask?.cancel()
        pendingDownloadRetryTask = nil
        state = .loading
        if vaultId == nil {
            await initialize()
        } else {
            await refreshFromStorage()
        }
    }
    #endif

    func refreshFromStorage() async {
        if managesLibraries {
            defer { publishLibraries() }
            for child in libraries.values { await child.refreshFromStorage() }
            return
        }
        SyncStatusStore.shared.setSyncing()
        #if os(macOS)
        let decryptedNoteIDs = Set(decryptedNotes.map(\.id))
        #endif
        await reloadAllNotes()

        #if os(macOS)
        // A local save also reaches the external-change monitor. Keep notes that
        // are already open in this session decrypted across that disk refresh;
        // otherwise their body (and therefore their tags) disappears moments
        // after a successful save.
        let notesToRestore = lockedEncryptedNotes.filter { decryptedNoteIDs.contains($0.id) }
        for info in notesToRestore {
            do {
                _ = try await openEncryptedNote(info)
            } catch {
                MaintenanceLogStore.shared.record("decrypted_note_restore_failed", fields: [
                    "note_id": info.id,
                    "error": error.localizedDescription
                ])
            }
        }
        NotificationCenter.default.post(name: .vaultAttachmentsDidChange, object: nil)
        #endif

        if case .error(let message) = state {
            SyncStatusStore.shared.setFailed(message: message)
        } else {
            state = .ready
            if pendingDownloadCount > 0 {
                SyncStatusStore.shared.setPendingDownloads(count: pendingDownloadCount)
            } else {
                SyncStatusStore.shared.setSaved()
            }
            #if os(iOS)
            resumeAutomaticCloudDownloads()
            #endif
        }
    }

    func exportKeyFile() throws -> URL {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            return try child.exportKeyFile()
        }
        let key = try currentEncryptionKey()
        let keyMaterial = keyManager.keyToBase64(key)
        let keyId: String
        #if os(iOS)
        keyId = vaultId.flatMap { keyStore.loadKeyId(forVaultId: $0) } ?? UUID().uuidString
        #else
        keyId = settings.vaultKeyFileReference?.keyId ?? UUID().uuidString
        #endif
        let vaultKey = VaultKey(
            version: 2,
            app: VaultKey.appName,
            type: "vault_key",
            keyId: keyId,
            algorithm: VaultKey.algorithmAES256,
            createdAt: Date(),
            keyMaterial: keyMaterial
        )
        let data = try JSONEncoder.default.encode(vaultKey)

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateStr = dateFormatter.string(from: Date())
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal Note-密钥-\(dateStr).snkey")
        try data.write(to: tempURL)
        return tempURL
    }

    @discardableResult
    func createNote(body: String, isEncrypted: Bool, generatesTitle: Bool = true) async throws -> Note {
        if managesLibraries {
            guard let child = defaultLibrary else { throw StorageError.locationUnavailable }
            defer { publishLibraries() }
            return child.scoped(try await child.createNote(body: body, isEncrypted: isEncrypted, generatesTitle: generatesTitle))
        }
        guard !needsLocation else { throw StorageError.locationUnavailable }
        guard vaultId != nil else { throw VaultError.notReady }

        let noteId = UUID().uuidString
        let now = Date()

        let finalBody: String
        if isEncrypted {
            let key = try currentEncryptionKey()
            finalBody = try cryptoService.encryptMarkdownBody(body, using: key)
        } else {
            finalBody = body
        }

        let mdFile = MarkdownNoteFile(
            noteId: noteId,
            createdAt: now,
            updatedAt: now,
            title: generatesTitle ? Self.title(for: body) : nil,
            body: finalBody
        )

        let fileName = Self.uniqueFileName(for: generatesTitle ? body : "", storage: storage)
        guard let url = Self.urlForFileName(fileName, storage: storage) else {
            throw StorageError.locationUnavailable
        }
        try storage.saveMarkdownFile(mdFile, at: url)

        let entry = NoteIndexEntry(
            noteId: noteId,
            fileName: fileName,
            mode: isEncrypted ? .encrypted : .plain,
            location: .notes
        )
        noteIndex.upsert(entry)
        try storage.saveIndex(noteIndex)
        MaintenanceLogStore.shared.record("note_created", fields: [
            "note_id": noteId,
            "file": fileName,
            "mode": isEncrypted ? "encrypted" : "plain",
            "body_bytes": body.utf8.count
        ])

        let note = Note(
            id: noteId,
            body: body,
            createdAt: now,
            updatedAt: now,
            isEncrypted: isEncrypted
        )

        if isEncrypted {
            decryptedNotes.insert(note, at: 0)
        } else {
            plainNotes.insert(note, at: 0)
        }

        return note
    }

    @discardableResult
    func updateNote(_ note: Note, body: String, renameIfUntitled: Bool = true) async throws -> Note {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            let saved = try await child.updateNote(
                note.identified(by: id), body: body, renameIfUntitled: renameIfUntitled
            )
            return child.scoped(saved)
        }
        guard let _ = vaultId else { throw VaultError.notReady }
        let latestNote = readableNotes.first(where: { $0.id == note.id }) ?? note
        #if os(macOS)
        // A refresh may have replaced latestNote with another writer's version.
        // Compare disk against the same editor revision as sourceUpdatedAt.
        let baseline = note
        #else
        let baseline = latestNote
        #endif
        return try await saveReadableNote(
            baseline,
            body: body,
            mode: latestNote.isEncrypted ? .encrypted : .plain,
            sourceUpdatedAt: note.updatedAt,
            renameIfUntitled: renameIfUntitled
        ).note
    }

    func loadAttachments(for noteId: String, location: NoteFileLocation = .notes) async -> [NoteAttachment] {
        if managesLibraries {
            guard let (child, id) = try? owner(noteId) else { return [] }
            return await child.loadAttachments(for: id, location: location)
        }
        do {
            return try await fileIO.perform { [storage] in
                try storage.loadAttachmentManifest(for: noteId, location: location).attachments
            }
        } catch {
            return []
        }
    }

    #if os(macOS)
    func hasAttachments(for noteId: String) -> Bool {
        if managesLibraries {
            guard let (child, id) = try? owner(noteId) else { return false }
            return child.hasAttachments(for: id)
        }
        return (try? storage.loadAttachmentManifest(for: noteId, location: .notes).attachments.isEmpty == false) ?? false
    }
    #endif

    func attachmentURL(
        for attachment: NoteAttachment,
        noteId: String,
        location: NoteFileLocation = .notes
    ) async throws -> URL {
        if managesLibraries {
            let (child, id) = try owner(noteId)
            return try await child.attachmentURL(for: attachment, noteId: id, location: location)
        }
        guard let url = storage.attachmentFileURL(
            for: noteId,
            fileName: attachment.fileName,
            location: location
        ) else {
            throw StorageError.locationUnavailable
        }
        return try await fileIO.perform { [storage] in
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw AttachmentError.attachmentMissing
            }
            try storage.ensureAttachmentFileIsReadable(at: url)
            return url
        }
    }

    #if os(macOS)
    nonisolated private static let maxAttachmentCount = 20
    nonisolated private static let maxAttachmentBytes: Int64 = 25 * 1024 * 1024

    func importImageAttachments(
        from urls: [URL],
        for note: Note,
        currentBody: String
    ) async throws -> AttachmentMutationResult {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            let result = try await child.importImageAttachments(from: urls, for: note.identified(by: id), currentBody: currentBody)
            return AttachmentMutationResult(note: child.scoped(result.note), attachments: result.attachments,
                importedCount: result.importedCount, skippedCount: result.skippedCount, skippedReasons: result.skippedReasons)
        }
        guard vaultId != nil else { throw VaultError.notReady }
        guard !urls.isEmpty else {
            return AttachmentMutationResult(
                note: note,
                attachments: await loadAttachments(for: note.id),
                importedCount: 0,
                skippedCount: 0,
                skippedReasons: []
            )
        }

        let candidates = try await fileIO.perform {
            Self.prepareAttachmentCandidates(
                from: urls,
                maxBytes: Self.maxAttachmentBytes
            )
        }
        let existing = await loadAttachments(for: note.id)
        let availableSlots = max(0, Self.maxAttachmentCount - existing.count)
        let accepted = Array(candidates.valid.prefix(availableSlots))
        var skippedReasons = candidates.reasons
        if candidates.valid.count > accepted.count {
            skippedReasons.append("已达到每篇笔记最多 \(Self.maxAttachmentCount) 张图片的限制")
        }

        guard !accepted.isEmpty else {
            return AttachmentMutationResult(
                note: note,
                attachments: existing,
                importedCount: 0,
                skippedCount: urls.count,
                skippedReasons: skippedReasons
            )
        }

        let latestNote = readableNotes.first(where: { $0.id == note.id }) ?? note
        let saved = try await saveReadableNote(
            latestNote,
            body: currentBody,
            mode: latestNote.isEncrypted ? .encrypted : .plain,
            sourceUpdatedAt: note.updatedAt,
            renameIfUntitled: false
        )

        let result = try await fileIO.perform { [storage] in
            try Self.executeAttachmentImport(
                candidates: accepted,
                note: saved.note,
                storage: storage,
                maxBytes: Self.maxAttachmentBytes
            )
        }
        updateReadableNoteBaseline(result.note)
        objectWillChange.send()
        NotificationCenter.default.post(name: .vaultAttachmentsDidChange, object: note.id)
        return AttachmentMutationResult(
            note: result.note,
            attachments: result.attachments,
            importedCount: result.importedCount,
            skippedCount: urls.count - result.importedCount,
            skippedReasons: skippedReasons
        )
    }

    func removeAttachment(
        id attachmentId: String,
        from note: Note,
        currentBody: String
    ) async throws -> AttachmentMutationResult {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            let result = try await child.removeAttachment(id: attachmentId, from: note.identified(by: id), currentBody: currentBody)
            return AttachmentMutationResult(note: child.scoped(result.note), attachments: result.attachments,
                importedCount: result.importedCount, skippedCount: result.skippedCount, skippedReasons: result.skippedReasons)
        }
        guard vaultId != nil else { throw VaultError.notReady }
        let existing = await loadAttachments(for: note.id)
        guard existing.contains(where: { $0.id == attachmentId }) else {
            throw AttachmentError.attachmentMissing
        }

        let latestNote = readableNotes.first(where: { $0.id == note.id }) ?? note
        let saved = try await saveReadableNote(
            latestNote,
            body: currentBody,
            mode: latestNote.isEncrypted ? .encrypted : .plain,
            sourceUpdatedAt: note.updatedAt,
            renameIfUntitled: false
        )

        let result = try await fileIO.perform { [storage] in
            try Self.executeAttachmentRemoval(
                attachmentId: attachmentId,
                note: saved.note,
                storage: storage
            )
        }
        updateReadableNoteBaseline(result.note)
        objectWillChange.send()
        NotificationCenter.default.post(name: .vaultAttachmentsDidChange, object: note.id)
        return result
    }

    private func updateReadableNoteBaseline(_ updatedNote: Note) {
        if updatedNote.isEncrypted {
            if let index = decryptedNotes.firstIndex(where: { $0.id == updatedNote.id }) {
                decryptedNotes[index] = updatedNote
            }
        } else if let index = plainNotes.firstIndex(where: { $0.id == updatedNote.id }) {
            plainNotes[index] = updatedNote
        }
    }

    private struct AttachmentCandidate: Sendable {
        let url: URL
        let originalFileName: String
        let contentType: String
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    private struct PreparedAttachmentCandidates: Sendable {
        let valid: [AttachmentCandidate]
        let reasons: [String]
    }

    private struct AttachmentExecutionResult: Sendable {
        let note: Note
        let attachments: [NoteAttachment]
        let importedCount: Int
    }

    nonisolated private static func prepareAttachmentCandidates(
        from urls: [URL],
        maxBytes: Int64
    ) -> PreparedAttachmentCandidates {
        var valid: [AttachmentCandidate] = []
        var reasons: [String] = []
        let fm = FileManager.default

        for url in urls {
            guard fm.fileExists(atPath: url.path),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey]),
                  let size = values.fileSize else {
                reasons.append("找不到 \(url.lastPathComponent)")
                continue
            }

            let byteCount = Int64(size)
            guard byteCount <= maxBytes else {
                reasons.append(AttachmentError.tooLarge(maxBytes: maxBytes).localizedDescription)
                continue
            }

            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                reasons.append("无法读取 \(url.lastPathComponent)")
                continue
            }

            let sourceType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
            let type = values.contentType
                ?? UTType(filenameExtension: url.pathExtension)
                ?? sourceType
                ?? .data
            guard type.conforms(to: .image) || sourceType?.conforms(to: .image) == true else {
                reasons.append("不支持 \(url.lastPathComponent)")
                continue
            }

            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int
            let height = properties?[kCGImagePropertyPixelHeight] as? Int
            valid.append(AttachmentCandidate(
                url: url,
                originalFileName: url.lastPathComponent,
                contentType: type.identifier,
                pixelWidth: width,
                pixelHeight: height
            ))
        }

        return PreparedAttachmentCandidates(valid: valid, reasons: reasons)
    }

    nonisolated private static func executeAttachmentImport(
        candidates: [AttachmentCandidate],
        note: Note,
        storage: VaultStorage,
        maxBytes: Int64
    ) throws -> AttachmentExecutionResult {
        guard let directory = storage.attachmentDirectoryURL(for: note.id, location: .notes) else {
            throw StorageError.locationUnavailable
        }
        let fm = FileManager.default
        let manifestURL = storage.attachmentManifestURL(for: note.id, location: .notes)
        let hadDirectory = fm.fileExists(atPath: directory.path)
        let hadManifest = manifestURL.map { fm.fileExists(atPath: $0.path) } ?? false
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        var manifest = try storage.loadAttachmentManifest(for: note.id, location: .notes)
        let originalManifest = manifest
        guard manifest.attachments.count + candidates.count <= Self.maxAttachmentCount else {
            throw AttachmentError.limitReached(maxCount: Self.maxAttachmentCount)
        }
        var added: [NoteAttachment] = []
        var copiedURLs: [URL] = []
        let startingOrder = (manifest.attachments.map(\.order).max() ?? -1) + 1

        do {
            for (offset, candidate) in candidates.enumerated() {
                let values = try candidate.url.resourceValues(forKeys: [.fileSizeKey])
                guard let fileSize = values.fileSize else { throw StorageError.fileReadFailed }
                let bytes = Int64(fileSize)
                guard bytes <= maxBytes else { throw AttachmentError.tooLarge(maxBytes: maxBytes) }

                let id = UUID().uuidString
                let sourceExtension = candidate.url.pathExtension.isEmpty
                    ? "img"
                    : candidate.url.pathExtension.lowercased()
                let fileName = "\(id).\(sourceExtension)"
                let destination = directory.appendingPathComponent(fileName)
                try fm.copyItem(at: candidate.url, to: destination)
                copiedURLs.append(destination)

                let data = try Data(contentsOf: candidate.url)
                let digest = SHA256.hash(data: data)
                    .map { String(format: "%02x", $0) }
                    .joined()
                added.append(NoteAttachment(
                    id: id,
                    fileName: fileName,
                    originalFileName: candidate.originalFileName,
                    contentType: candidate.contentType,
                    order: startingOrder + offset,
                    byteCount: bytes,
                    pixelWidth: candidate.pixelWidth,
                    pixelHeight: candidate.pixelHeight,
                    sha256: digest
                ))
            }

            manifest.attachments.append(contentsOf: added)
            try storage.saveAttachmentManifest(manifest, for: note.id, location: .notes)
            let updatedNote = try touchNoteUpdatedAt(note, storage: storage)
            return AttachmentExecutionResult(
                note: updatedNote,
                attachments: manifest.attachments.sorted { $0.order < $1.order },
                importedCount: added.count
            )
        } catch {
            for url in copiedURLs { try? fm.removeItem(at: url) }
            if hadManifest {
                try? storage.saveAttachmentManifest(originalManifest, for: note.id, location: .notes)
            } else {
                if let manifestURL { try? fm.removeItem(at: manifestURL) }
                if !hadDirectory,
                   let remaining = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
                   remaining.isEmpty {
                    try? fm.removeItem(at: directory)
                }
            }
            throw error
        }
    }

    nonisolated private static func executeAttachmentRemoval(
        attachmentId: String,
        note: Note,
        storage: VaultStorage
    ) throws -> AttachmentMutationResult {
        var manifest = try storage.loadAttachmentManifest(for: note.id, location: .notes)
        guard let attachment = manifest.attachments.first(where: { $0.id == attachmentId }) else {
            throw AttachmentError.attachmentMissing
        }

        manifest.attachments.removeAll { $0.id == attachmentId }
        manifest.tombstones.append(NoteAttachmentTombstone(id: attachmentId))
        try storage.saveAttachmentManifest(manifest, for: note.id, location: .notes)
        if let fileURL = storage.attachmentFileURL(for: note.id, fileName: attachment.fileName, location: .notes) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        let updatedNote = try touchNoteUpdatedAt(note, storage: storage)
        return AttachmentMutationResult(
            note: updatedNote,
            attachments: manifest.attachments.sorted { $0.order < $1.order },
            importedCount: 0,
            skippedCount: 0,
            skippedReasons: []
        )
    }

    nonisolated private static func touchNoteUpdatedAt(_ note: Note, storage: VaultStorage) throws -> Note {
        guard let entry = try storage.loadIndex()?.entry(for: note.id),
              entry.location == .notes,
              let container = storage.containerURL else {
            throw StorageError.fileNotFound
        }
        let noteURL = container.appendingPathComponent(entry.fileName)
        var file = try storage.loadMarkdownFile(at: noteURL)
        let now = Date()
        file.updatedAt = now
        try storage.saveMarkdownFile(file, at: noteURL)
        return Note(
            id: note.id,
            body: note.body,
            createdAt: note.createdAt,
            updatedAt: now,
            isEncrypted: note.isEncrypted
        )
    }
    #endif

    @discardableResult
    func updateNoteMode(_ note: Note, body: String, mode: NoteMode) async throws -> Note {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return child.scoped(try await child.updateNoteMode(note.identified(by: id), body: body, mode: mode))
        }
        guard let _ = vaultId else { throw VaultError.notReady }
        let latestNote = readableNotes.first(where: { $0.id == note.id }) ?? note
        let fileMode: NoteFileMode = mode == .encrypted ? .encrypted : .plain
        return try await saveReadableNote(
            latestNote,
            body: body,
            mode: fileMode,
            sourceUpdatedAt: note.updatedAt
        ).note
    }

    func encryptNoteForEditing(_ note: Note, body: String) async throws -> (note: Note, ciphertext: String) {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            let result = try await child.encryptNoteForEditing(note.identified(by: id), body: body)
            return (child.scoped(result.note), result.ciphertext)
        }
        guard let _ = vaultId else { throw VaultError.notReady }
        _ = try currentEncryptionKey()
        let latestNote = readableNotes.first(where: { $0.id == note.id }) ?? note
        return try await saveReadableNote(latestNote, body: body, mode: .encrypted, sourceUpdatedAt: note.updatedAt)
    }

    func decryptEncryptedNoteBody(_ note: Note) async throws -> String {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return try await child.decryptEncryptedNoteBody(note.identified(by: id))
        }
        let key = try currentEncryptionKey()
        guard let entry = noteIndex.entry(for: note.id),
              entry.mode == .encrypted,
              let url = Self.urlForEntry(entry, storage: storage) else {
            throw StorageError.fileNotFound
        }
        let mdFile = try await fileIO.perform { [storage] in try storage.loadMarkdownFile(at: url) }
        return try cryptoService.decryptMarkdownBody(mdFile.body, using: key)
    }

    // ponytail: single global IO lane; per-note lanes only if profiling demands
    private func saveReadableNote(
        _ note: Note,
        body: String,
        mode: NoteFileMode,
        sourceUpdatedAt: Date? = nil,
        renameIfUntitled: Bool = true
    ) async throws -> (note: Note, ciphertext: String) {
        let now = Date()
        let isEncrypted = mode == .encrypted
        // Resolve the key on the main actor (throws if missing); the actual disk work
        // runs off-main on the serial IO lane.
        let encryptionKey: CryptoKit.SymmetricKey? = isEncrypted ? try currentEncryptionKey() : nil
        let indexSnapshot = noteIndex
        let autoRename = settings.autoRenameNotesOnSave

        let outcome = try await fileIO.perform { [storage] in
            try Self.executeSave(
                note: note,
                body: body,
                mode: mode,
                sourceUpdatedAt: sourceUpdatedAt,
                renameIfUntitled: renameIfUntitled,
                autoRename: autoRename,
                encryptionKey: encryptionKey,
                storage: storage,
                index: indexSnapshot,
                now: now
            )
        }

        noteIndex = outcome.updatedIndex
        let updatedNote = outcome.updatedNote
        if isEncrypted {
            plainNotes.removeAll { $0.id == note.id }
            if let index = decryptedNotes.firstIndex(where: { $0.id == note.id }) {
                decryptedNotes[index] = updatedNote
            } else {
                decryptedNotes.insert(updatedNote, at: 0)
            }
        } else {
            decryptedNotes.removeAll { $0.id == note.id }
            if let index = plainNotes.firstIndex(where: { $0.id == note.id }) {
                plainNotes[index] = updatedNote
            } else {
                plainNotes.insert(updatedNote, at: 0)
            }
        }
        lockedEncryptedNotes.removeAll { $0.id == note.id }

        // Surface the disk version that would otherwise be silently overwritten as a
        // real, visible note (P1-2).
        if let conflict = outcome.conflictNote {
            if conflict.isEncrypted {
                decryptedNotes.insert(conflict, at: 0)
            } else {
                plainNotes.insert(conflict, at: 0)
            }
        }

        return (updatedNote, outcome.finalBody)
    }

    nonisolated struct SaveOutcome: Sendable {
        let updatedIndex: NoteIndex
        let updatedNote: Note
        let finalBody: String
        let conflictNote: Note?
    }

    /// Off-main disk work for a save: conflict check, conflict-preserve, write, delete
    /// stale file, persist index. Pure over its inputs so the serial IO lane can run it.
    nonisolated private static func executeSave(
        note: Note,
        body: String,
        mode: NoteFileMode,
        sourceUpdatedAt: Date?,
        renameIfUntitled: Bool,
        autoRename: Bool,
        encryptionKey: CryptoKit.SymmetricKey?,
        storage: VaultStorage,
        index inputIndex: NoteIndex,
        now: Date
    ) throws -> SaveOutcome {
        var index = inputIndex
        let isEncrypted = mode == .encrypted
        let finalBody: String
        if isEncrypted {
            guard let key = encryptionKey else { throw CryptoError.keyNotFound }
            finalBody = try CryptoService.shared.encryptMarkdownBody(body, using: key)
        } else {
            finalBody = body
        }

        guard let currentEntry = index.entry(for: note.id),
              let currentURL = urlForEntry(currentEntry, storage: storage) else {
            throw StorageError.locationUnavailable
        }

        func decryptedIfPossible(_ file: MarkdownNoteFile) -> String {
            guard file.isEncrypted, let key = encryptionKey else { return file.body }
            return (try? CryptoService.shared.decryptMarkdownBody(file.body, using: key)) ?? file.body
        }

        let diskFile = try? storage.loadMarkdownFile(at: currentURL)
        let stableTitle = stableExistingTitle(for: currentEntry, mdFile: diskFile)
        let shouldRename = autoRename || (stableTitle == nil && renameIfUntitled)
        let existingTitle = autoRename ? nil : stableTitle
        let newFileName = shouldRename
            ? uniqueFileName(for: body, storage: storage, currentFileName: currentEntry.fileName)
            : currentEntry.fileName
        guard let targetURL = urlForFileName(newFileName, storage: storage) else {
            throw StorageError.locationUnavailable
        }

        var conflictNote: Note?
        if let diskFile {
            let baselineUpdatedAt = sourceUpdatedAt ?? note.updatedAt
            #if os(macOS)
            // A second writer can save within the same second. Body comparisons
            // below already exclude timestamp-only changes and identical writes.
            let diskIsNewer = diskFile.updatedAt > baselineUpdatedAt
            #else
            let diskIsNewer = diskFile.updatedAt.timeIntervalSince(baselineUpdatedAt) > 1
            #endif
            let diskLogical = decryptedIfPossible(diskFile)
            let bodyDiffers = diskLogical != note.body
            MaintenanceLogStore.shared.record("note_save_conflict_check", fields: [
                "note_id": note.id,
                "current_file": currentURL.lastPathComponent,
                "target_file": targetURL.lastPathComponent,
                "mode": mode.rawValue,
                "disk_is_newer": diskIsNewer,
                "body_differs": bodyDiffers,
                "body_bytes": body.utf8.count
            ])
            #if os(macOS)
            let needsConflictCopy = diskIsNewer && bodyDiffers && diskLogical != body
            #else
            let needsConflictCopy = diskIsNewer && bodyDiffers
            #endif
            if needsConflictCopy {
                // Keep the disk version as a visible "conflict copy" note instead of
                // overwriting it into an invisible conflicts/ folder.
                let conflictId = UUID().uuidString
                let baseTitle = diskFile.title
                    ?? NoteTitleFormatter.displayTitle(fromFileName: currentEntry.fileName, emptyTitle: "")
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd HH:mm"
                let suffix = "（冲突副本 \(formatter.string(from: now))）"
                let conflictTitle = baseTitle.isEmpty ? suffix : "\(baseTitle)\(suffix)"
                let conflictFileName = "\(conflictId).md"
                if let conflictURL = urlForFileName(conflictFileName, storage: storage) {
                    let conflictFile = MarkdownNoteFile(
                        noteId: conflictId,
                        createdAt: diskFile.createdAt,
                        updatedAt: diskFile.updatedAt,
                        title: conflictTitle,
                        body: diskFile.body    // raw disk body — keeps encryption
                    )
                    #if os(macOS)
                    // Never overwrite the disk version when its backup failed.
                    try storage.saveMarkdownFile(conflictFile, at: conflictURL)
                    #else
                    try? storage.saveMarkdownFile(conflictFile, at: conflictURL)
                    #endif
                    try? cloneAttachmentDirectory(
                        fromNoteId: note.id,
                        toNoteId: conflictId,
                        source: storage,
                        destination: storage
                    )
                    index.upsert(NoteIndexEntry(noteId: conflictId, fileName: conflictFileName, mode: currentEntry.mode, location: .notes))
                    conflictNote = Note(
                        id: conflictId,
                        body: decryptedIfPossible(conflictFile),
                        createdAt: diskFile.createdAt,
                        updatedAt: diskFile.updatedAt,
                        isEncrypted: currentEntry.mode == .encrypted
                    )
                    MaintenanceLogStore.shared.record("note_save_conflict_preserved", fields: [
                        "note_id": note.id,
                        "conflict_note_id": conflictId,
                        "conflict_file": conflictFileName
                    ])
                }
            }
        }

        let mdFile = MarkdownNoteFile(
            noteId: note.id,
            createdAt: note.createdAt,
            updatedAt: now,
            title: existingTitle ?? (shouldRename ? title(for: body) : nil),
            body: finalBody
        )
        try storage.saveMarkdownFile(mdFile, at: targetURL)

        if currentURL != targetURL && FileManager.default.fileExists(atPath: currentURL.path) {
            try? storage.permanentlyDeleteFile(at: currentURL)
        }

        if let entry = index.entry(for: note.id) {
            index.upsert(NoteIndexEntry(
                noteId: entry.noteId,
                fileName: newFileName,
                mode: mode,
                location: entry.location,
                deletedAt: entry.deletedAt,
                purgeAfter: entry.purgeAfter,
                originalLocation: entry.originalLocation
            ))
        } else {
            index.upsert(NoteIndexEntry(noteId: note.id, fileName: newFileName, mode: mode, location: .notes))
        }
        try storage.saveIndex(index)
        MaintenanceLogStore.shared.record("note_saved", fields: [
            "note_id": note.id,
            "file": newFileName,
            "mode": mode.rawValue,
            "renamed": currentURL != targetURL,
            "body_bytes": body.utf8.count
        ])

        let updatedNote = Note(
            id: note.id,
            body: body,
            createdAt: note.createdAt,
            updatedAt: now,
            isEncrypted: isEncrypted
        )
        return SaveOutcome(updatedIndex: index, updatedNote: updatedNote, finalBody: finalBody, conflictNote: conflictNote)
    }

    func renameNote(_ note: Note, title: String, limitsLength: Bool = true) async throws {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return try await child.renameNote(note.identified(by: id), title: title, limitsLength: limitsLength)
        }
        guard let entry = noteIndex.entry(for: note.id), entry.location == .notes else {
            throw StorageError.fileNotFound
        }
        guard let cleanedTitle = NoteTitleFormatter.sanitizedGeneratedTitle(title, limitsLength: limitsLength) else {
            throw StorageError.invalidData
        }

        let newFileName = Self.uniqueFileName(
            forTitle: cleanedTitle,
            storage: storage,
            currentFileName: entry.fileName
        )
        guard let currentURL = Self.urlForEntry(entry, storage: storage),
              let targetURL = Self.urlForFileName(newFileName, storage: storage) else {
            throw StorageError.locationUnavailable
        }

        var mdFile = try storage.loadMarkdownFile(at: currentURL)
        mdFile.title = cleanedTitle
        try storage.saveMarkdownFile(mdFile, at: targetURL)
        if currentURL != targetURL && FileManager.default.fileExists(atPath: currentURL.path) {
            try storage.permanentlyDeleteFile(at: currentURL)
        }
        noteIndex.upsert(NoteIndexEntry(
            noteId: entry.noteId,
            fileName: newFileName,
            mode: entry.mode,
            location: entry.location,
            deletedAt: entry.deletedAt,
            purgeAfter: entry.purgeAfter,
            originalLocation: entry.originalLocation
        ))
        try storage.saveIndex(noteIndex)
        MaintenanceLogStore.shared.record("note_renamed", fields: [
            "note_id": note.id,
            "from": entry.fileName,
            "to": newFileName
        ])
        objectWillChange.send()
    }

    func deleteNote(_ note: Note) async throws {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return try await child.deleteNote(note.identified(by: id))
        }
        let now = Date()
        let purgeAfter = now.addingTimeInterval(30 * 86400)

        guard let entry = noteIndex.entry(for: note.id),
              let srcURL = Self.urlForEntry(entry, storage: storage) else {
            throw StorageError.fileNotFound
        }
        guard FileManager.default.fileExists(atPath: srcURL.path) else { return }
        guard let trashURL = storage.trashFileURL(for: note.id) else {
            throw StorageError.locationUnavailable
        }

        let mdFile = try storage.loadMarkdownFile(at: srcURL)
        let trashFile = MarkdownNoteFile(
            noteId: mdFile.noteId,
            createdAt: mdFile.createdAt,
            updatedAt: now,
            title: mdFile.title ?? Self.title(for: note.body),
            body: mdFile.body
        )
        try storage.saveMarkdownFile(trashFile, at: trashURL)
        try storage.moveAttachmentDirectory(
            for: note.id,
            from: .notes,
            to: .trash
        )
        try storage.permanentlyDeleteFile(at: srcURL)

        noteIndex.upsert(NoteIndexEntry(
            noteId: entry.noteId,
            fileName: "\(note.id).md",
            mode: entry.mode,
            location: .trash,
            deletedAt: now,
            purgeAfter: purgeAfter,
            originalLocation: .notes
        ))
        try storage.saveIndex(noteIndex)
        MaintenanceLogStore.shared.record("note_deleted_to_trash", fields: [
            "note_id": note.id,
            "source_file": srcURL.lastPathComponent,
            "trash_file": trashURL.lastPathComponent,
            "mode": entry.mode.rawValue
        ])

        decryptedNotes.removeAll { $0.id == note.id }
        plainNotes.removeAll { $0.id == note.id }
        lockedEncryptedNotes.removeAll { $0.id == note.id }

        await reloadTrashOnly()
    }

    func discardEmptyNote(_ note: Note) async throws {
        try await discardEmptyNote(note, body: note.body)
    }

    func discardEmptyNote(_ note: Note, body: String) async throws {
        if managesLibraries {
            let (child, id) = try owner(note.id)
            defer { publishLibraries() }
            return try await child.discardEmptyNote(note.identified(by: id), body: body)
        }
        guard body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let manifest = try? storage.loadAttachmentManifest(for: note.id, location: .notes),
           !manifest.attachments.isEmpty {
            return
        }

        if let entry = noteIndex.entry(for: note.id),
           let url = Self.urlForEntry(entry, storage: storage),
           FileManager.default.fileExists(atPath: url.path) {
            try storage.permanentlyDeleteFile(at: url)
        }
        try? storage.permanentlyDeleteAttachmentDirectory(for: note.id, location: .notes)
        noteIndex.removeEntry(for: note.id)
        try? storage.saveIndex(noteIndex)

        decryptedNotes.removeAll { $0.id == note.id }
        plainNotes.removeAll { $0.id == note.id }
        lockedEncryptedNotes.removeAll { $0.id == note.id }
    }

    func clearEmptyReadableNotes() async throws -> Int {
        if managesLibraries {
            defer { publishLibraries() }
            var total = 0
            for child in libraries.values { total += try await child.clearEmptyReadableNotes() }
            return total
        }
        let emptyNotes = readableNotes.filter { note in
            guard note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let manifest = try? storage.loadAttachmentManifest(for: note.id, location: .notes),
               !manifest.attachments.isEmpty {
                return false
            }
            #if os(iOS)
            // A cloud-only placeholder has an empty body only because its content
            // hasn't downloaded yet — deleting it would lose the real note (P0-2).
            if isCloudOnly(note) { return false }
            #endif
            return true
        }
        for note in emptyNotes {
            try await deleteNote(note)
        }
        return emptyNotes.count
    }

    func deleteLockedNote(_ info: EncryptedNoteInfo) async throws {
        if managesLibraries {
            let (child, id) = try owner(info.id)
            defer { publishLibraries() }
            return try await child.deleteLockedNote(info.identified(by: id))
        }
        let now = Date()
        let purgeAfter = now.addingTimeInterval(30 * 86400)

        let mdFile = try storage.loadMarkdownFile(at: info.url)
        guard let trashURL = storage.trashFileURL(for: info.id) else {
            throw StorageError.locationUnavailable
        }

        let trashFile = MarkdownNoteFile(
            noteId: mdFile.noteId,
            createdAt: mdFile.createdAt,
            updatedAt: now,
            title: mdFile.title,
            body: mdFile.body
        )
        try storage.saveMarkdownFile(trashFile, at: trashURL)
        try storage.moveAttachmentDirectory(
            for: info.id,
            from: .notes,
            to: .trash
        )
        try storage.permanentlyDeleteFile(at: info.url)

        if let entry = noteIndex.entry(for: info.id) {
            noteIndex.upsert(NoteIndexEntry(
                noteId: entry.noteId,
                fileName: "\(info.id).md",
                mode: entry.mode,
                location: .trash,
                deletedAt: now,
                purgeAfter: purgeAfter,
                originalLocation: .notes
            ))
            try storage.saveIndex(noteIndex)
        }

        lockedEncryptedNotes.removeAll { $0.id == info.id }
        await reloadTrashOnly()
    }

    func restoreTrashNote(_ trashNote: TrashNote) async throws {
        if managesLibraries {
            let (child, id) = try owner(trashNote.id)
            defer { publishLibraries() }
            return try await child.restoreTrashNote(trashNote.identified(by: id))
        }
        guard let srcURL = storage.trashFileURL(for: trashNote.id) else {
            throw StorageError.locationUnavailable
        }
        guard FileManager.default.fileExists(atPath: srcURL.path) else { return }

        let mdFile = try storage.loadMarkdownFile(at: srcURL)
        let restoredBody = trashNote.body ?? trashNote.title
        let restoredFileName = Self.uniqueFileName(for: restoredBody, storage: storage)
        guard let dstURL = Self.urlForFileName(restoredFileName, storage: storage) else {
            throw StorageError.locationUnavailable
        }
        let restoredFile = MarkdownNoteFile(
            noteId: mdFile.noteId,
            createdAt: mdFile.createdAt,
            updatedAt: Date(),
            title: mdFile.title ?? Self.title(for: restoredBody),
            body: mdFile.body
        )
        try storage.saveMarkdownFile(restoredFile, at: dstURL)
        try storage.moveAttachmentDirectory(
            for: trashNote.id,
            from: .trash,
            to: .notes
        )
        try storage.permanentlyDeleteFile(at: srcURL)

        if let entry = noteIndex.entry(for: trashNote.id) {
            noteIndex.upsert(NoteIndexEntry(
                noteId: entry.noteId,
                fileName: restoredFileName,
                mode: entry.mode,
                location: .notes
            ))
            try storage.saveIndex(noteIndex)
        }

        trashNotes.removeAll { $0.id == trashNote.id }
        await reloadAllNotes()
    }

    func permanentlyDeleteTrashNote(_ trashNote: TrashNote) async throws {
        if managesLibraries {
            let (child, id) = try owner(trashNote.id)
            defer { publishLibraries() }
            return try await child.permanentlyDeleteTrashNote(trashNote.identified(by: id))
        }
        try storage.permanentlyDeleteFile(at: trashNote.url)
        try storage.permanentlyDeleteAttachmentDirectory(for: trashNote.id, location: .trash)
        noteIndex.removeEntry(for: trashNote.id)
        try? storage.saveIndex(noteIndex)
        trashNotes.removeAll { $0.id == trashNote.id }
    }

    func emptyTrash() async throws {
        if managesLibraries {
            defer { publishLibraries() }
            for child in libraries.values { try await child.emptyTrash() }
            return
        }
        try storage.emptyTrash()
        noteIndex.entries.removeAll { $0.location == .trash }
        try storage.saveIndex(noteIndex)
        trashNotes = []
    }

    func purgeExpiredTrash() async {
        if managesLibraries {
            defer { publishLibraries() }
            for child in libraries.values { await child.purgeExpiredTrash() }
            return
        }
        do {
            let loadedIndex = try await Task.detached(priority: .utility) { [storage, noteIndex] in
                var index = noteIndex
                let changed = Self.purgeExpiredTrash(in: &index, storage: storage)
                if changed {
                    try storage.saveIndex(index)
                }
                return index
            }.value
            noteIndex = loadedIndex
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    nonisolated private static func purgeExpiredTrash(
        in index: inout NoteIndex,
        storage: VaultStorage,
        now: Date = Date()
    ) -> Bool {
        var purgedIds: [String] = []
        for entry in index.entries where entry.location == .trash {
            if let purgeAfter = entry.purgeAfter, purgeAfter <= now {
                if let url = storage.trashFileURL(for: entry.noteId) {
                    try? storage.permanentlyDeleteFile(at: url)
                }
                try? storage.permanentlyDeleteAttachmentDirectory(for: entry.noteId, location: .trash)
                purgedIds.append(entry.noteId)
            }
        }
        if !purgedIds.isEmpty {
            for id in purgedIds {
                index.removeEntry(for: id)
            }
            return true
        }
        return false
    }

    private func requestSelectedKeyDownloadIfNeeded(at url: URL) throws {
        let resourceKeys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let values = try? url.resourceValues(forKeys: resourceKeys),
              values.isUbiquitousItem == true else {
            return
        }

        let status = values.ubiquitousItemDownloadingStatus
        if status == .current || status == .downloaded {
            return
        }

        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            MaintenanceLogStore.shared.record("vault_key_icloud_download_requested", fields: [
                "file": url.lastPathComponent
            ])
        } catch {
            MaintenanceLogStore.shared.record("vault_key_icloud_download_request_failed", fields: [
                "file": url.lastPathComponent,
                "error": error.localizedDescription
            ])
        }

        throw VaultKeyFileError.keyDownloadPending
    }

    private func reloadTrashOnly() async {
        let preferredMode = settings.preferredNoteMode
        let snapshot = try? await Task.detached(priority: .userInitiated) { [storage, noteIndex, currentKey, preferredMode] in
            try Self.loadNotesSnapshot(
                storage: storage,
                index: noteIndex,
                currentKey: currentKey,
                preferredMode: preferredMode
            )
        }.value
        if let snap = snapshot {
            trashNotes = snap.trashNotes
        }
    }

    func batchDeleteNotes(_ items: [NoteListItem]) async throws -> (deleted: Int, errors: Int) {
        var deleted = 0
        var errors = 0
        for item in items {
            do {
                switch item {
                case .readable(let note):
                    try await deleteNote(note)
                case .locked(let info):
                    try await deleteLockedNote(info)
                }
                deleted += 1
            } catch {
                errors += 1
            }
        }
        return (deleted, errors)
    }

    #if os(iOS)
    @discardableResult
    func batchCopyNotesToClipboard(_ items: [NoteListItem]) -> (copied: Int, skipped: Int) {
        var plainBodies: [String] = []
        var skipped = 0
        for item in items {
            switch item {
            case .readable(let note):
                if note.isEncrypted || isCloudOnly(note) {
                    // Encrypted, or a not-yet-downloaded cloud placeholder (empty body) — skip (P0-2).
                    skipped += 1
                } else {
                    plainBodies.append(note.body)
                }
            case .locked:
                skipped += 1
            }
        }
        if !plainBodies.isEmpty {
            UIPasteboard.general.string = plainBodies.joined(separator: "\n\n---\n\n")
        }
        return (plainBodies.count, skipped)
    }
    #endif

    func exportReadableNotesAsZip() throws -> (url: URL, exportedCount: Int, skippedCount: Int) {
        let sortedPlain = plainNotes.sorted { $0.updatedAt > $1.updatedAt }
        #if os(iOS)
        // Cloud-only placeholders have empty bodies until downloaded — exporting them
        // would ship blank files, so skip and count them (no on-the-fly download). (P0-2)
        let plainOnly = sortedPlain.filter { !isCloudOnly($0) }
        let cloudOnlySkipped = sortedPlain.count - plainOnly.count
        #else
        let plainOnly = sortedPlain
        let cloudOnlySkipped = 0
        #endif
        let skippedCount = decryptedNotes.count + lockedEncryptedNotes.count + cloudOnlySkipped

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateStr = dateFormatter.string(from: Date())

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal Note-笔记-\(dateStr)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let fileDateFormatter = DateFormatter()
        fileDateFormatter.dateFormat = "yyyy-MM-dd-HHmmss"

        for (index, note) in plainOnly.enumerated() {
            let timestamp = fileDateFormatter.string(from: note.updatedAt)
            let (library, originalID) = managesLibraries ? try owner(note.id) : (self, note.id)
            let shortId = String(originalID.prefix(6))
            let safeIndex = String(format: "%03d", index + 1)
            let fileName = "\(safeIndex)-\(timestamp)-\(shortId).md"
            let fileURL = tmpDir.appendingPathComponent(fileName)

            let mdFile = MarkdownNoteFile(
                noteId: originalID,
                createdAt: note.createdAt,
                updatedAt: note.updatedAt,
                title: Self.title(for: note.body),
                body: note.body
            )
            let data = try mdFile.render()
            try data.write(to: fileURL, options: .atomic)

            let attachmentDirectory = tmpDir.appendingPathComponent(
                "\(fileURL.deletingPathExtension().lastPathComponent).attachments",
                isDirectory: true
            )
            try exportAttachmentDirectory(
                for: originalID,
                to: attachmentDirectory,
                storage: library.storage
            )
        }

        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal Note-笔记-\(dateStr).zip")
        try ZipUtility.createZip(from: tmpDir, to: zipURL)
        try? FileManager.default.removeItem(at: tmpDir)

        return (zipURL, plainOnly.count, skippedCount)
    }

    func handleEnterForeground() async {
        // Never destroys the key. Non-destructive session unlock happens via
        // AppLockStore.unlock() (Face ID / passcode) → unlockSession() (P0-4).
        await purgeExpiredTrash()
    }
}

nonisolated enum NoteListItem: Identifiable, Equatable {
    case readable(Note)
    case locked(EncryptedNoteInfo)

    var id: String {
        switch self {
        case .readable(let note): return note.id
        case .locked(let info): return info.id
        }
    }

    var createdAt: Date {
        switch self {
        case .readable(let note): return note.createdAt
        case .locked(let info): return info.createdAt
        }
    }

    var updatedAt: Date {
        switch self {
        case .readable(let note): return note.updatedAt
        case .locked(let info): return info.updatedAt
        }
    }
}

nonisolated enum VaultError: Error, LocalizedError {
    case notReady
    case keyNotLoaded

    var errorDescription: String? {
        switch self {
        case .notReady: return "加密空间未就绪"
        case .keyNotLoaded: return "密钥未加载，无法创建或编辑加密笔记"
        }
    }
}

#if os(iOS)
nonisolated enum CloudNoteDownloadError: Error, LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}
#endif

nonisolated enum VaultKeyFileError: Error, LocalizedError, Equatable {
    case fileMissing
    case fileMoved
    case permissionDenied
    case invalidFile
    case unsupportedFileExtension
    case keyReplaced
    case keyMismatch
    case keyAlreadyConfigured
    case encryptedNotesExist
    case keyDownloadPending

    var errorDescription: String? {
        switch self {
        case .fileMissing:
            return "找不到密钥，请确认 U 盘、同步盘或文件位置可用。"
        case .fileMoved:
            return "密钥已不在原位置，请将它移回原路径，或重新定位密钥。"
        case .permissionDenied:
            return "无法读取密钥，请重新选择密钥。"
        case .invalidFile:
            return "密钥格式无效。"
        case .unsupportedFileExtension:
            return "请选择有效的 Seal Note 密钥。"
        case .keyReplaced:
            return "密钥已被替换或内容被修改，请重新定位原密钥。"
        case .keyMismatch:
            return "密钥不匹配，无法解密当前加密笔记。"
        case .keyAlreadyConfigured:
            return "已经存在密钥引用，请先移除当前密钥引用。"
        case .encryptedNotesExist:
            return "仍有加密笔记，请先删除全部加密笔记，或先全部解密成明文。"
        case .keyDownloadPending:
            return "密钥仍在从 iCloud 下载，请稍后再试。"
        }
    }
}

/// Serial IO lane. Actor methods are mutually exclusive and `op` runs synchronously
/// inside `perform` (no suspension), so disk mutations never interleave and never run
/// on the main actor (P0/P1-2).
actor VaultFileIO {
    func perform<T: Sendable>(_ op: @Sendable () throws -> T) async throws -> T {
        try op()
    }
}

nonisolated enum EncryptedNoteConversionError: Error, LocalizedError, Equatable {
    case filesUnavailable(remaining: Int, converted: Int)

    var errorDescription: String? {
        switch self {
        case .filesUnavailable(let remaining, let converted):
            let progress = converted > 0 ? "已将 \(converted) 条笔记解密为明文。" : "尚未解密任何笔记。"
            return "\(progress)另有 \(remaining) 条笔记文件缺失或尚未从 iCloud 下载，已保留这些记录和密钥引用。请确认 iCloud 同步完成或恢复文件后重试。"
        }
    }
}
