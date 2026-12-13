import Foundation

nonisolated enum StorageDestination: String, CaseIterable, Codable, Identifiable {
    case folder, iCloud, googleDrive
    var id: Self { self }

    var title: String {
        switch self {
        case .folder: "自选文件夹"
        case .iCloud: "iCloud 云盘"
        case .googleDrive: "Google Drive"
        }
    }
}

/// A checkmark expresses intent. Only resolved, authorized destinations can be used.
nonisolated struct StorageSelection: Codable, Equatable {
    var preferred: StorageDestination?
    #if os(macOS)
    var checked: Set<StorageDestination> = []
    #else
    var checked: Set<StorageDestination> = [.folder]
    #endif
    var locations: [StorageDestination: StorageLocation] = [:]

    var canApply: Bool {
        !checked.isEmpty && checked.allSatisfy { locations[$0] != nil }
    }

    mutating func setChecked(_ enabled: Bool, for destination: StorageDestination) {
        if enabled {
            #if os(macOS)
            if destination == .folder && locations[.folder] == nil { return }
            #endif
            checked.insert(destination)
        } else {
            checked.remove(destination)
        }
    }

    static func isCloudDirectory(_ url: URL) -> Bool {
        if FileManager.default.isUbiquitousItem(at: url) { return true }
        let components = url.standardizedFileURL.pathComponents
        guard let mobile = components.firstIndex(of: "Mobile Documents"),
              mobile + 1 < components.count else { return false }
        let container = components[mobile + 1]
        return container == "com~apple~CloudDocs" || container.hasPrefix("iCloud~")
    }
}

extension StorageSelection {
    static let key = "SealNote.storageSelection.v2"

    static func restore(from defaults: UserDefaults) -> Self {
        var result = savedSelection(from: defaults)
        #if os(macOS)
        if result.locations[.folder] == nil { result.checked.remove(.folder) }
        // Keep previously selected custom iCloud folders accessible as ordinary folders.
        if defaults === UserDefaults.standard, let saved = result.locations[.iCloud],
           let url = try? saved.openFolder().containerURL, !isSystemCloudDirectory(url) {
            let enabled = result.checked.remove(.iCloud) != nil
            if result.locations[.folder] == nil {
                result.locations[.folder] = saved
                if enabled { result.checked.insert(.folder) }
                if result.preferred == .iCloud { result.preferred = .folder }
            }
            result.locations[.iCloud] = nil
        }
        if result.locations[.iCloud] == nil {
            if let data = defaults.data(forKey: "SealNoteMac.iCloudDocumentsBookmark") {
                let cloud = StorageLocation.folder(data)
                if let url = try? cloud.openFolder().containerURL, isSystemCloudDirectory(url) {
                    result.locations[.iCloud] = cloud
                    result.checked.insert(.iCloud)
                }
            }
            if defaults === UserDefaults.standard {
                result.discoverCloudLibrary(at: systemCloudDocuments)
            }
        }
        #endif
        return result
    }

    #if os(macOS)
    static var systemCloudDocuments: URL {
        // A sandboxed build's home directory points into its app container.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Mobile Documents/iCloud~com~xuweinan~sealnote/Documents", isDirectory: true)
    }

    static func isSystemCloudDirectory(_ url: URL) -> Bool {
        url.standardizedFileURL.path == systemCloudDocuments.standardizedFileURL.path
    }

    mutating func discoverCloudLibrary(at url: URL) {
        // A saved but unchecked bookmark means the user explicitly disabled this library.
        guard locations[.iCloud] == nil,
              FileManager.default.fileExists(atPath: url.path),
              let cloud = try? StorageLocation.bookmark(url),
              (try? cloud.openFolder()) != nil else { return }
        locations[.iCloud] = cloud
        checked.insert(.iCloud)
    }
    #endif

    private static func savedSelection(from defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: key),
           let saved = try? Foundation.JSONDecoder().decode(Self.self, from: data) {
            return saved
        }
        var result = Self()
        if let previous = StorageLocation.load(from: defaults) {
            switch previous {
            case .drive:
                result.checked = [.googleDrive]
                result.locations[.googleDrive] = previous
            case .folder:
                if let url = try? previous.openFolder().containerURL, isCloudDirectory(url) {
                    result.locations[.iCloud] = previous
                    result.checked.insert(.iCloud)
                } else {
                    result.locations[.folder] = previous
                    result.checked.insert(.folder)
                }
            }
        }
        return result
    }

    func persist(to defaults: UserDefaults) throws {
        defaults.set(try Foundation.JSONEncoder().encode(self), forKey: Self.key)
    }
}

// Across independent libraries the same on-disk ID is valid more than once.
// Never persist the UI namespace to the Markdown file or attachment directory.
extension Note {
    nonisolated func identified(by id: String) -> Self {
        Self(id: id, body: body, createdAt: createdAt, updatedAt: updatedAt, isEncrypted: isEncrypted)
    }
}

extension EncryptedNoteInfo {
    nonisolated func identified(by id: String) -> Self {
        Self(id: id, url: url, title: title, ciphertextPreview: ciphertextPreview,
             fileSize: fileSize, createdAt: createdAt, updatedAt: updatedAt)
    }
}

extension TrashNote {
    nonisolated func identified(by id: String) -> Self {
        Self(id: id, isEncrypted: isEncrypted, createdAt: createdAt, updatedAt: updatedAt,
             deletedAt: deletedAt, purgeAfter: purgeAfter, url: url, title: title,
             body: body, ciphertextPreview: ciphertextPreview, fileSize: fileSize)
    }
}
