import Foundation

/// GitBonsai's OAuth App on GitHub. Device flow needs only its public client id; no client secret ships in the app.
public enum GitHubOAuth {
    /// The client id of the OAuth App "GitBonsai" (github.com → Settings → Developer settings → OAuth Apps, "Enable Device Flow" checked).
    public static let clientID = "Ov23liD02ePATwkclc7v"
    /// Pull requests of private repositories need `repo`; GitHub offers no read-only scope for them.
    fileprivate static let scopes = "repo"

}

/// GitHub's device flow (RFC 8628): the app shows a code, the user enters it in the browser, the app polls until GitHub hands out the token.
/// With token expiration on, GitHub adds a refresh token; a device-flow token refreshes with the client id alone, without a client secret.
struct GitHubDeviceFlow: Sendable {
    private let transport: any HTTPTransport
    private let clientID: String
    private let sleep: @Sendable (Duration) async throws -> Void

    init(transport: any HTTPTransport, clientID: String = GitHubOAuth.clientID, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.transport = transport
        self.clientID = clientID
        self.sleep = sleep
    }

    func start(now: Date = Date()) async throws -> DeviceAuthorization {
        let object = try await post("https://github.com/login/device/code", ["client_id": clientID, "scope": GitHubOAuth.scopes])
        if let error = object["error"] as? String { throw Self.failure(error) }
        guard let deviceCode = object["device_code"] as? String, let userCode = object["user_code"] as? String, let uri = (object["verification_uri"] as? String).flatMap(URL.init(string:)) else { throw SignInError.unexpected("device code") }
        let interval = (object["interval"] as? Int) ?? 5
        let expiresIn = (object["expires_in"] as? Int) ?? 900
        return DeviceAuthorization(userCode: userCode, verificationURL: uri, deviceCode: deviceCode, interval: .seconds(interval), expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)))
    }

    /// Polls until the user authorized the code, and returns the credential. Cancelling the task stops polling.
    func credential(for authorization: DeviceAuthorization, now: @Sendable () -> Date = Date.init) async throws -> HostingCredential {
        var interval = authorization.interval
        while true {
            try await sleep(interval)
            let object = try await post("https://github.com/login/oauth/access_token", ["client_id": clientID, "device_code": authorization.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            if let credential = Self.credential(object, now: now()) { return credential }
            switch object["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval = .seconds((object["interval"] as? Int) ?? Int(interval.components.seconds) + 5)
            case let error?: throw Self.failure(error)
            case nil: throw SignInError.unexpected("token")
            }
        }
    }

    /// Exchanges `refreshToken` for a new access and refresh token; GitHub then rejects both old ones.
    func refresh(_ refreshToken: String, now: Date = Date()) async throws -> HostingCredential {
        let object = try await post("https://github.com/login/oauth/access_token", ["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refreshToken])
        if let credential = Self.credential(object, now: now) { return credential }
        switch object["error"] as? String {
        case "bad_refresh_token", "unauthorized_client", "incorrect_client_credentials": throw HostingError.unauthorized
        case let error?: throw HostingError.unexpected(error)
        case nil: throw HostingError.unexpected("refresh")
        }
    }

    private static func credential(_ object: [String: Any], now: Date) -> HostingCredential? {
        guard let accessToken = object["access_token"] as? String else { return nil }
        let expiresAt = (object["expires_in"] as? Int).map { now.addingTimeInterval(TimeInterval($0)) }
        return HostingCredential(accessToken: accessToken, refreshToken: object["refresh_token"] as? String, expiresAt: expiresAt)
    }

    private static func failure(_ error: String) -> SignInError {
        switch error {
        case "access_denied": .denied
        case "expired_token": .expired
        case "incorrect_client_credentials", "unsupported_grant_type", "device_flow_disabled", "unauthorized_client": .notConfigured
        default: .unexpected(error)
        }
    }

    private func post(_ address: String, _ form: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("GitBonsai", forHTTPHeaderField: "User-Agent")
        var components = URLComponents()
        components.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await transport.send(request)
        // An unknown client id answers 404 without a body worth reading.
        if response.statusCode == 404 { throw SignInError.notConfigured }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SignInError.unexpected("HTTP \(response.statusCode)") }
        return object
    }
}
