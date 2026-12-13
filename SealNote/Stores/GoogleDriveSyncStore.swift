import Combine
import Foundation
import GoogleSignIn

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

@MainActor
final class GoogleDriveSyncStore: ObservableObject {
    static let shared = GoogleDriveSyncStore()

    private static let scope = "https://www.googleapis.com/auth/drive.file"

    @Published private(set) var folders: [GoogleDriveAPI.DriveFile] = []
    @Published private(set) var connectingAccount: String?
    private(set) var activeDirectory = ""
    private(set) var selectedAccountID: String?
    @Published private(set) var activeName = ""
    @Published private(set) var status: String?
    @Published private(set) var isWorking = false

    private var mutations: AnyCancellable?
    private var networkChanges: AnyCancellable?
    private var scheduledSync: Task<Void, Never>?
    private var needsSync = false

    var isConfigured: Bool {
        guard let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
              clientID.hasSuffix(".apps.googleusercontent.com"),
              let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] else {
            return false
        }
        let scheme = clientID.split(separator: ".").reversed().joined(separator: ".")
        return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true }
    }

    // The selected account is fixed for the life of VaultStore. Existing editor
    // sessions and CLI requests therefore keep their original file URLs.
    func storage(for location: StorageLocation) -> FolderStorage {
        guard case .drive(let accountID, let directory, _) = location else { preconditionFailure() }
        let accountDirectory = GoogleDriveSnapshot.sha256(Data("\(accountID):\(directory)".utf8))
        let root = URL.applicationSupportDirectory
            .appendingPathComponent("SealNote/GoogleDrive", isDirectory: true)
            .appendingPathComponent(accountDirectory, isDirectory: true)
            .appendingPathComponent("Vault", isDirectory: true)
        return FolderStorage(containerURL: root, cache: true)
    }

    func connect(vault: VaultStore) async {
        let activeAccountID = vault.googleDriveAccountID
        guard !isWorking else { return }
        isWorking = true
        defer {
            isWorking = false
            scheduleSyncIfNeeded(for: vault)
        }
        do {
            guard isConfigured else { throw GoogleDriveError.configuration }
            #if os(macOS)
            guard let window = NSApp.keyWindow else { throw GoogleDriveError.presentation }
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: window, hint: nil, additionalScopes: [Self.scope]
            )
            #elseif os(iOS)
            guard var presenter = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .compactMap({ $0.keyWindow?.rootViewController })
                .first else { throw GoogleDriveError.presentation }
            while let presented = presenter.presentedViewController { presenter = presented }
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter, hint: nil, additionalScopes: [Self.scope]
            )
            #endif
            guard let accountID = result.user.userID else { throw GoogleDriveError.authorization }
            guard (activeAccountID ?? selectedAccountID).map({ $0 == accountID }) ?? true else {
                GIDSignIn.sharedInstance.signOut()
                throw GoogleDriveError.differentAccount
            }
            // Check API activation and scope before changing the selected vault.
            let api = try await authorizedAPI(for: accountID)
            folders = try await api.folders()
            connectingAccount = accountID
            status = nil
        } catch let error as NSError where error.domain == kGIDSignInErrorDomain
            && error.code == GIDSignInError.canceled.rawValue {
            // Closing Google's consent UI keeps the current selection.
        } catch {
            status = error.localizedDescription
        }
    }

    func activate(_ location: StorageLocation) {
        guard case .drive(let account, let directory, let name) = location else {
            selectedAccountID = nil
            activeName = ""
            activeDirectory = ""
            return
        }
        activeDirectory = directory
        selectedAccountID = account
        activeName = name
    }

    func cancelSelection() {
        connectingAccount = nil
        folders = []
    }

    func choose(_ folder: GoogleDriveAPI.DriveFile?, name: String, vault: VaultStore) async {
        guard let account = connectingAccount, !isWorking else { return }
        isWorking = true
        defer { isWorking = false; scheduleSyncIfNeeded(for: vault) }
        do {
            let api = try await authorizedAPI(for: account)
            let chosen: GoogleDriveAPI.DriveFile
            if let folder { chosen = folder }
            else { chosen = try await api.createFolder(named: name) }
            let candidate = try await authorizedAPI(for: account, directory: chosen.id)
            _ = try await GoogleDriveVaultSync.history(from: candidate.revisions())
            let location = StorageLocation.drive(account: account, directory: chosen.id, name: chosen.name)
            cancelSelection()
            status = nil
            try await vault.selectLocation(location)
        } catch { status = error.localizedDescription }
    }

    func flushBeforeSwitch(accountID: String, root: URL, fileIO: VaultFileIO) async throws {
        scheduledSync?.cancel()
        scheduledSync = nil
        needsSync = false
        try await synchronize(accountID: accountID, root: root, fileIO: fileIO, atLaunch: false)
        guard !needsSync else { throw GoogleDriveError.conflict }
    }

    func prepare(accountID: String, root: URL, fileIO: VaultFileIO) async throws {
        do {
            try await synchronize(accountID: accountID, root: root, fileIO: fileIO, atLaunch: true)
        } catch {
            needsSync = true
            // An established cache is usable offline. A failed first download
            // must never be mistaken for a new empty Google Drive vault.
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent("notes.json").path),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent(".meta/vault.json").path) else {
                throw error
            }
        }
    }

    func observeChanges(in root: URL, vault: VaultStore) {
        guard mutations == nil else { return }
        let prefix = root.path + "/"
        mutations = NotificationCenter.default.publisher(for: .vaultStorageDidMutate)
            .compactMap { $0.userInfo?["path"] as? String }
            .filter { $0.hasPrefix(prefix) }
            .sink { [weak self, weak vault] _ in
                Task { @MainActor in
                    guard let self, let vault else { return }
                    self.status = "有更改等待上传。"
                    self.needsSync = true
                    self.scheduleSyncIfNeeded(for: vault)
                }
            }
        networkChanges = SyncStatusStore.shared.$isNetworkAvailable
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self, weak vault] _ in
                Task { @MainActor in
                    guard let self, let vault else { return }
                    self.status = "有更改等待上传。"
                    self.needsSync = true
                    self.scheduleSyncIfNeeded(for: vault)
                }
            }
        scheduleSyncIfNeeded(for: vault)
    }

    func syncNow(vault: VaultStore, root: URL, accountID: String, fileIO: VaultFileIO) async {
        guard !isWorking, selectedAccountID == accountID else { return }
        scheduledSync?.cancel()
        scheduledSync = nil
        needsSync = false
        defer { scheduleSyncIfNeeded(for: vault) }
        try? await synchronize(accountID: accountID, root: root, fileIO: fileIO, atLaunch: false)
    }

    private func scheduleSyncIfNeeded(for vault: VaultStore) {
        guard needsSync, scheduledSync == nil, !isWorking,
              let accountID = vault.googleDriveAccountID, selectedAccountID == accountID else { return }
        scheduledSync = Task { [weak self, weak vault] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, let vault else { return }
            self.scheduledSync = nil
            await vault.syncGoogleDriveNow()
        }
    }

    private func synchronize(accountID: String, root: URL, fileIO: VaultFileIO, atLaunch: Bool) async throws {
        isWorking = true
        status = "正在与 Google Drive 同步…"
        defer { isWorking = false }
        do {
            let api = try await authorizedAPI(for: accountID)
            let sync = GoogleDriveVaultSync(root: root, fileIO: fileIO)
            switch try await sync.sync(using: api, atLaunch: atLaunch) {
            case .current, .downloaded, .uploaded:
                status = "已与 Google Drive 同步。"
            case .changesPending:
                needsSync = true
                status = "有本机更改等待上传。"
            }
        } catch {
            status = error.localizedDescription
            throw error
        }
    }

    private func authorizedAPI(for accountID: String, directory: String? = nil) async throws -> GoogleDriveAPI {
        guard isConfigured else { throw GoogleDriveError.configuration }
        let signIn = GIDSignIn.sharedInstance
        let user: GIDGoogleUser
        if let current = signIn.currentUser {
            user = current
        } else if signIn.hasPreviousSignIn() {
            user = try await signIn.restorePreviousSignIn()
        } else {
            throw GoogleDriveError.authorization
        }
        guard user.userID == accountID else { throw GoogleDriveError.differentAccount }
        guard user.grantedScopes?.contains(Self.scope) == true else { throw GoogleDriveError.authorization }
        let refreshed = try await user.refreshTokensIfNeeded()
        return GoogleDriveAPI(token: refreshed.accessToken.tokenString, directory: directory ?? activeDirectory)
    }
}
