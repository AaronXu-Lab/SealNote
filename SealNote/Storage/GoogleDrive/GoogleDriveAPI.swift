import Foundation

nonisolated enum GoogleDriveError: LocalizedError {
    case configuration, presentation, authorization, differentAccount
    case response(Int), invalidSnapshot, tooLarge, conflict, missingHistory, restartRequired

    var errorDescription: String? {
        switch self {
        case .configuration: return "此版本尚未配置 Google OAuth。"
        case .presentation: return "请打开设置窗口后再连接 Google Drive。"
        case .authorization: return "请重新连接 Google Drive，并授予文件访问权限。"
        case .differentAccount: return "请使用当前笔记库关联的 Google 账号。"
        case .response(let status): return "Google Drive 请求失败（HTTP \(status)）。"
        case .invalidSnapshot: return "笔记库快照无效，已保留本机笔记。"
        case .tooLarge: return "笔记库快照超过 64 MiB，已保留本机笔记。"
        case .conflict: return "本机和 Google Drive 都有其他版本，已保留各版本并暂停同步。"
        case .missingHistory: return "Google Drive 缺少此笔记库的同步记录，已保留本机笔记。"
        case .restartRequired: return "Google Drive 有新版本，重新打开 Seal Note 后下载。"
        }
    }
}

nonisolated struct GoogleDriveRevision: Equatable {
    static let namePrefix = "sealnote-v1-"
    static let genesis = String(repeating: "0", count: 64)

    let fileID: String
    let parent: String
    let digest: String
    let storesSnapshot: Bool

    var id: String { Self.id(parent: parent, digest: digest) }

    static func id(parent: String, digest: String) -> String {
        GoogleDriveSnapshot.sha256(Data("\(parent)-\(digest)".utf8))
    }

    var name: String { "\(Self.namePrefix)\(parent)-\(digest).\(storesSnapshot ? "snvault" : "snrev")" }

    init(fileID: String, parent: String, digest: String, storesSnapshot: Bool = true) {
        self.fileID = fileID
        self.parent = parent
        self.digest = digest
        self.storesSnapshot = storesSnapshot
    }

    init(fileID: String, name: String) throws {
        let nameParts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard nameParts.count == 2, nameParts[0].hasPrefix(Self.namePrefix),
              nameParts[1] == "snvault" || nameParts[1] == "snrev" else {
            throw GoogleDriveError.invalidSnapshot
        }
        let parts = nameParts[0].dropFirst(Self.namePrefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) else { throw GoogleDriveError.invalidSnapshot }
        self.init(fileID: fileID, parent: String(parts[0]), digest: String(parts[1]), storesSnapshot: nameParts[1] == "snvault")
    }
}

nonisolated protocol GoogleDriveTransport: Sendable {
    func revisions() async throws -> [GoogleDriveRevision]
    func download(_ revision: GoogleDriveRevision) async throws -> Data
    func upload(_ data: Data, revision: GoogleDriveRevision) async throws
    func retire(_ revision: GoogleDriveRevision, markerExists: Bool) async throws
}

nonisolated struct GoogleDriveAPI: GoogleDriveTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    let directory: String
    let token: String
    private let session: URLSession

    init(token: String, directory: String, session: URLSession? = nil) {
        self.directory = directory
        self.token = token
        self.session = session ?? Self.session
    }

    private struct Metadata: Encodable {
        let name: String
        let parents: [String]
    }

    struct DriveFile: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    private struct FilePage: Decodable {
        let files: [DriveFile]?
        let nextPageToken: String?
        let incompleteSearch: Bool?
    }

    func revisions() async throws -> [GoogleDriveRevision] {
        guard !directory.isEmpty, directory.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw GoogleDriveError.missingHistory
        }
        return try await files(query: "'\(directory)' in parents and name contains '\(GoogleDriveRevision.namePrefix)'")
            .map { try GoogleDriveRevision(fileID: $0.id, name: $0.name) }
    }

    func folders() async throws -> [DriveFile] {
        try await files(query: "mimeType = 'application/vnd.google-apps.folder' and appProperties has { key='sealnote' and value='apple-v1' }")
    }

    #if os(macOS)
    static func availableFolderName(among names: Set<String>) -> String {
        let base = "Seal Note"
        var name = base
        var suffix = 2
        while names.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        return name
    }

    func defaultFolder() async throws -> DriveFile {
        // A marker, never a matching display name, identifies our library across Macs.
        let marked = try await files(query: "mimeType = 'application/vnd.google-apps.folder' and appProperties has { key='sealnoteDefault' and value='apple-v1' }")
        if let existing = marked.min(by: { $0.id < $1.id }) { return existing }
        // drive.file only exposes files granted to this app.
        let siblings = try await files(query: "'root' in parents and name contains 'Seal Note'")
        let name = Self.availableFolderName(among: Set(siblings.map(\.name)))
        return try await createFolder(named: name, isDefault: true)
    }
    #endif

    func createFolder(named name: String, isDefault: Bool = false) async throws -> DriveFile {
        var create = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id,name")!)
        create.httpMethod = "POST"
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var properties = ["sealnote": "apple-v1"]
        if isDefault { properties["sealnoteDefault"] = "apple-v1" }
        create.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": "application/vnd.google-apps.folder",
            "appProperties": properties
        ])
        let (data, _) = try await request(create)
        return try Foundation.JSONDecoder().decode(DriveFile.self, from: data)
    }

    private func files(query: String) async throws -> [DriveFile] {
        var result: [DriveFile] = []
        var pageToken: String?
        repeat {
            var url = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            url.queryItems = [
                .init(name: "spaces", value: "drive"),
                .init(name: "q", value: "trashed = false and " + query),
                .init(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name)"),
                .init(name: "pageSize", value: "1000")
            ]
            if let pageToken { url.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
            let (data, _) = try await request(URLRequest(url: url.url!))
            let page = try Foundation.JSONDecoder().decode(FilePage.self, from: data)
            guard page.incompleteSearch != true else { throw GoogleDriveError.missingHistory }
            result += page.files ?? []
            pageToken = page.nextPageToken
        } while pageToken != nil
        return result
    }

    func download(_ revision: GoogleDriveRevision) async throws -> Data {
        let fileURL = URL(string: "https://www.googleapis.com/drive/v3/files")!.appendingPathComponent(revision.fileID)
        let url = fileURL.appending(queryItems: [.init(name: "alt", value: "media")])
        let (temporaryURL, response) = try await session.download(for: authorized(URLRequest(url: url)))
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        _ = try checked(response)
        let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= GoogleDriveSnapshot.maxBytes else { throw GoogleDriveError.tooLarge }
        return try Data(contentsOf: temporaryURL)
    }

    func upload(_ data: Data, revision: GoogleDriveRevision) async throws {
        let endpoint = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!
        var start = URLRequest(url: endpoint)
        start.httpMethod = "POST"
        start.setValue("application/json", forHTTPHeaderField: "Content-Type")
        start.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(data.count), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try Foundation.JSONEncoder().encode(Metadata(name: revision.name, parents: [directory]))
        let (_, response) = try await request(start)
        guard let location = response.value(forHTTPHeaderField: "Location"),
              let uploadURL = URL(string: location),
              uploadURL.scheme == "https", uploadURL.host == endpoint.host else {
            throw GoogleDriveError.invalidSnapshot
        }

        // Restart an interrupted transfer on the next sync. The revision name
        // lets the next listing recognize a transfer that actually completed.
        var upload = URLRequest(url: uploadURL)
        upload.httpMethod = "PUT"
        upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        upload.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        let (_, completed) = try await session.upload(for: authorized(upload), from: data)
        _ = try checked(completed)
    }

    func retire(_ revision: GoogleDriveRevision, markerExists: Bool) async throws {
        let endpoint = URL(string: "https://www.googleapis.com/drive/v3/files")!
        if !markerExists {
            let marker = GoogleDriveRevision(fileID: "", parent: revision.parent, digest: revision.digest, storesSnapshot: false)
            var create = URLRequest(url: endpoint)
            create.httpMethod = "POST"
            create.setValue("application/json", forHTTPHeaderField: "Content-Type")
            create.httpBody = try Foundation.JSONEncoder().encode(Metadata(name: marker.name, parents: [directory]))
            _ = try await request(create)
        }
        var delete = URLRequest(url: endpoint.appendingPathComponent(revision.fileID))
        delete.httpMethod = "DELETE"
        let (_, response) = try await session.data(for: authorized(delete))
        if (response as? HTTPURLResponse)?.statusCode == 404 { return }
        _ = try checked(response)
    }

    private func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func request(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: authorized(request))
        return (data, try checked(response))
    }

    private func checked(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw GoogleDriveError.invalidSnapshot }
        if response.statusCode == 401 { throw GoogleDriveError.authorization }
        guard (200...299).contains(response.statusCode) else { throw GoogleDriveError.response(response.statusCode) }
        return response
    }
}
