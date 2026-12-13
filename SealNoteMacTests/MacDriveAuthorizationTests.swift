import AppAuth
import GTMAppAuth
import XCTest
@testable import Seal_Note

@MainActor
final class MacDriveAuthorizationTests: XCTestCase {
    private let client = UUID().uuidString.lowercased() + ".apps.googleusercontent.com"

    func testDefaultDirectoryUsesFirstFreeSuffix() {
        XCTAssertEqual(GoogleDriveAPI.availableFolderName(among: []), "Seal Note")
        XCTAssertEqual(GoogleDriveAPI.availableFolderName(among: ["Seal Note"]), "Seal Note 2")
        XCTAssertEqual(GoogleDriveAPI.availableFolderName(among: ["Seal Note 4", "Seal Note 2", "Seal Note"]), "Seal Note 3")
    }

    func testAuthorizationRequest() throws {
        let auth = MacDriveAuthorization(clientID: client)
        let request = try auth.request()
        XCTAssertEqual(request.redirectURL?.absoluteString, "com.googleusercontent.apps." + client.components(separatedBy: ".")[0] + ":/oauth2callback")
        XCTAssertEqual(request.codeChallengeMethod, "S256")
        XCTAssertNotNil(request.codeVerifier)
        XCTAssertNotNil(request.nonce)
        XCTAssertNotEqual(request.state, try auth.request().state)
        XCTAssertEqual(request.additionalParameters?["access_type"], "offline")
        XCTAssertThrowsError(try MacDriveAuthorization(clientID: "").request())
    }

    private func makeSession(scope: String) throws -> AuthSession {
        let request = try MacDriveAuthorization(clientID: client).request()
        let response = OIDAuthorizationResponse(request: request, parameters: ["code": "test" as NSString])
        let token = OIDTokenResponse(request: try XCTUnwrap(response.tokenExchangeRequest()), parameters: [
            "scope": scope as NSString, "refresh_token": "mock-refresh" as NSString,
            "access_token": "mock-token" as NSString, "expires_in": NSNumber(value: 3600),
            "token_type": "Bearer" as NSString
        ])
        return AuthSession(authState: OIDAuthState(authorizationResponse: response, tokenResponse: token),
                           userID: "account")
    }

    func testLoginKeychainAndAccountIsolation() async throws {
        let store = GTMAppAuth.KeychainStore(itemName: "SealNote.GoogleDrive." + client,
                                             keychainAttributes: [.useFileBasedKeychain])
        let auth = MacDriveAuthorization(clientID: client)
        let session = try makeSession(scope: "openid " + MacDriveAuthorization.scope)
        XCTAssertThrowsError(try auth.validate(makeSession(scope: "openid"), expectedAccount: nil))
        XCTAssertThrowsError(try auth.validate(session, expectedAccount: "other"))
        XCTAssertThrowsError(try MacDriveAuthorization(clientID: "other").validate(session, expectedAccount: nil))
        try store.save(authSession: session)
        defer { try? store.removeAuthSession() }
        let restored = try await auth.accessToken(for: "account")
        XCTAssertEqual(restored, "mock-token")
    }
}
