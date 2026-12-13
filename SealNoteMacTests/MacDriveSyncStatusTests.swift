import AppAuth
import XCTest
@testable import Seal_Note

@MainActor
final class MacDriveSyncStatusTests: XCTestCase {
    func testGalleryAbsoluteTimeUsesLocalCalendarBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 3)))
        func formatted(_ secondsAgo: TimeInterval) -> String {
            DateFormatters.formatAbsoluteTime(now.addingTimeInterval(-secondsAgo), relativeTo: now, calendar: calendar)
        }
        XCTAssertEqual(formatted(60), "00:02")
        XCTAssertEqual(formatted(240), "01/01 23:59")
        XCTAssertEqual(formatted(86400 + 240), "2025/12/31 23:59")
        XCTAssertEqual(formatted(.infinity), "—")
    }

    func testIdleAndPendingSyncCadence() {
        let status = MacDriveSyncStatus()
        XCTAssertNil(status.description)
        XCTAssertEqual(status.nextDelay(hasChanges: false), .seconds(300))
        XCTAssertEqual(status.nextDelay(hasChanges: true), .seconds(30))
    }

    func testFailureTakesPrecedenceUntilNextSuccess() {
        var status = MacDriveSyncStatus()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        status.completed(at: date)
        XCTAssertEqual(status.description, "上次同步：" + DateFormatters.formatAbsoluteTime(date))
        status.failed(GoogleDriveError.conflict)
        XCTAssertEqual(status.description, GoogleDriveError.conflict.localizedDescription)
        XCTAssertEqual(status.lastSuccess, date)
        XCTAssertFalse(status.needsReconnect)
        status.completed(at: date.addingTimeInterval(300))
        XCTAssertNil(status.failure)
        XCTAssertEqual(status.lastSuccess, date.addingTimeInterval(300))
    }

    func testOnlyAuthorizationFailuresRequireLogin() {
        var status = MacDriveSyncStatus()
        for error in [GoogleDriveError.authorization, .differentAccount] {
            status.failed(error)
            XCTAssertTrue(status.needsReconnect)
            XCTAssertNil(status.nextDelay(hasChanges: true))
            status.completed()
            XCTAssertFalse(status.needsReconnect)
        }
        let offline = NSError(domain: OIDGeneralErrorDomain, code: OIDErrorCode.networkError.rawValue,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        status.failed(MacDriveAuthorization.authorizationFailure(offline))
        XCTAssertFalse(status.needsReconnect)
        XCTAssertNotNil(status.nextDelay(hasChanges: false))
        XCTAssertTrue(status.description?.contains("网络") == true)
        status.failed(GoogleDriveError.response(500))
        XCTAssertFalse(status.needsReconnect)
    }
}
