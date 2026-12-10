import Foundation

/// GitBonsai's OAuth App on GitHub. Device flow needs only its public client id; no client secret ships in the app.
public enum GitHubOAuth {
    /// The client id of the OAuth App "GitBonsai" (github.com → Settings → Developer settings → OAuth Apps, "Enable Device Flow" checked).
    public static let clientID = "Ov23liD02ePATwkclc7v"
    /// Pull requests of private repositories need `repo`; GitHub offers no read-only scope for them.
    public static let scopes = "repo"

}

/// GitHub's device flow (RFC 8628): the app shows a code, the user enters it in the browser, the app polls until GitHub hands out the token.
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

    /// Polls until the user authorized the code, and returns the token. Cancelling the task stops polling.
    func token(for authorization: DeviceAuthorization) async throws -> String {
        var interval = authorization.interval
        while true {
            try await sleep(interval)
            let object = try await post("https://github.com/login/oauth/access_token", ["client_id": clientID, "device_code": authorization.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            if let token = object["access_token"] as? String { return token }
            switch object["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval = .seconds((object["interval"] as? Int) ?? Int(interval.components.seconds) + 5)
            case let error?: throw Self.failure(error)
            case nil: throw SignInError.unexpected("token")
            }
        }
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
