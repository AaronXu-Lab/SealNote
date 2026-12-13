#if os(macOS)
import AppAuth
import AppKit
import GTMAppAuth

@MainActor
final class MacDriveAuthorization {
    static let shared = MacDriveAuthorization()
    static let scope = "https://www.googleapis.com/auth/drive.file"
    private let clientID: String
    private let keychain: GTMAppAuth.KeychainStore
    private var flow: OIDExternalUserAgentSession?
    private var session: AuthSession?

    init(clientID: String = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String ?? "") {
        self.clientID = clientID
        // The login keychain works without an Apple-provisioned access group.
        keychain = GTMAppAuth.KeychainStore(
            itemName: "SealNote.GoogleDrive." + clientID, keychainAttributes: [.useFileBasedKeychain]
        )
    }

    func request() throws -> OIDAuthorizationRequest {
        let scheme = clientID.split(separator: ".").reversed().joined(separator: ".")
        guard clientID.hasSuffix(".apps.googleusercontent.com"),
              let redirect = URL(string: scheme + ":/oauth2callback") else {
            throw GoogleDriveError.configuration
        }
        let config = OIDServiceConfiguration(
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!,
            issuer: URL(string: "https://accounts.google.com")
        )
        // AppAuth generates a fresh state, nonce and S256 PKCE challenge.
        return OIDAuthorizationRequest(
            configuration: config, clientId: clientID, scopes: ["openid", Self.scope],
            redirectURL: redirect, responseType: OIDResponseTypeCode,
            additionalParameters: ["access_type": "offline", "prompt": "select_account consent"]
        )
    }

    func resume(_ url: URL) {
        _ = try? flow?.resumeExternalUserAgentFlow(url)
    }

    static func authorizationFailure(_ error: Error?) -> Error {
        let underlying = error as NSError?
        if let network = underlying?.userInfo[NSUnderlyingErrorKey] as? URLError { return network }
        if let network = error as? URLError { return network }
        if let underlying, underlying.domain == OIDGeneralErrorDomain,
           [OIDErrorCode.networkError.rawValue, OIDErrorCode.serverError.rawValue].contains(underlying.code) {
            return URLError(.cannotConnectToHost)
        }
        return GoogleDriveError.authorization
    }

    func connect(window: NSWindow, expectedAccount: String?) async throws -> String {
        guard flow == nil else { throw GoogleDriveError.presentation }
        let request = try request()
        defer { flow = nil }
        let state: OIDAuthState = try await withCheckedThrowingContinuation { continuation in
            flow = OIDAuthState.authState(byPresenting: request, presenting: window) { state, error in
                if let state {
                    continuation.resume(returning: state)
                } else if let error = error as NSError?, error.domain == OIDGeneralErrorDomain,
                          error.code == OIDErrorCode.userCanceledAuthorizationFlow.rawValue {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(throwing: Self.authorizationFailure(error))
                }
            }
        }
        let candidate = AuthSession(authState: state)
        let account = try validate(candidate, expectedAccount: expectedAccount)
        try keychain.save(authSession: candidate)
        session = candidate
        return account
    }

    func validate(_ candidate: AuthSession, expectedAccount: String?) throws -> String {
        let state = candidate.authState
        guard state.lastAuthorizationResponse.request.clientID == clientID,
              let account = candidate.userID, !account.isEmpty,
              state.refreshToken?.isEmpty == false,
              state.scope?.split(separator: " ").contains(Substring(Self.scope)) == true else {
            throw GoogleDriveError.authorization
        }
        guard expectedAccount == nil || expectedAccount == account else { throw GoogleDriveError.differentAccount }
        return account
    }

    func accessToken(for account: String) async throws -> String {
        guard let current = session ?? (try? keychain.retrieveAuthSession()) else {
            throw GoogleDriveError.authorization
        }
        _ = try validate(current, expectedAccount: account)
        session = current
        let state = current.authState
        let previous = state.lastTokenResponse
        let token: String = try await withCheckedThrowingContinuation { continuation in
            state.performAction { token, _, error in
                if let token, error == nil {
                    continuation.resume(returning: token)
                } else {
                    continuation.resume(throwing: Self.authorizationFailure(error))
                }
            }
        }
        guard session === current else { throw GoogleDriveError.differentAccount }
        _ = try validate(current, expectedAccount: account)
        if previous !== state.lastTokenResponse {
            try keychain.save(authSession: current)
        }
        return token
    }
}
#endif
