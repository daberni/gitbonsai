import Foundation
import os

/// Performs one HTTP request. Injected so tests never reach the network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The network without cookies, credential storage or a URL cache: the Keychain is the only place a token lives.
/// Every request writes one line to the unified log (category `network`): method, host, status and duration public, the path private, headers and bodies never.
public struct URLSessionTransport: HTTPTransport {
    private static let logger = Logger(subsystem: "app.gitbonsai", category: "network")
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        let start = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let milliseconds = Self.milliseconds(since: start)
            Self.logger.debug("\(method, privacy: .public) \(host, privacy: .public)\(path, privacy: .private): \(http.statusCode, privacy: .public), \(milliseconds, privacy: .public) ms")
            return (data, http)
        } catch {
            let milliseconds = Self.milliseconds(since: start)
            Self.logger.error("\(method, privacy: .public) \(host, privacy: .public)\(path, privacy: .private): failed after \(milliseconds, privacy: .public) ms: \(error.localizedDescription, privacy: .private)")
            throw error
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }
}
