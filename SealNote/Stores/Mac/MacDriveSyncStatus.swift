#if os(macOS)
import Foundation

struct MacDriveSyncStatus {
    private(set) var lastSuccess: Date?
    private(set) var failure: String?
    private(set) var needsReconnect = false

    var description: String? {
        if let failure { return failure }
        guard let lastSuccess else { return nil }
        return "上次同步：" + DateFormatters.formatAbsoluteTime(lastSuccess)
    }

    mutating func completed(at date: Date = .now) {
        lastSuccess = date
        failure = nil
        needsReconnect = false
    }

    mutating func failed(_ error: Error) {
        switch error {
        case GoogleDriveError.authorization, GoogleDriveError.differentAccount:
            needsReconnect = true
            failure = error.localizedDescription
        case let network as URLError:
            needsReconnect = false
            failure = network.code == .notConnectedToInternet
                ? "网络已断开，联网后将自动重试。" : "暂时无法连接 Google Drive，稍后将自动重试。"
        default:
            needsReconnect = false
            failure = error.localizedDescription
        }
    }

    func nextDelay(hasChanges: Bool) -> Duration? {
        guard !needsReconnect else { return nil }
        return hasChanges ? .seconds(30) : .seconds(300)
    }
}
#endif
