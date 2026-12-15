import Foundation
import os
import Security

/// Where account credentials are kept. The accounts are the stored tokens: no second list in files or defaults that could disagree.
public protocol TokenStore: Sendable {
    /// The accounts with a stored token, in the order they signed in.
    func accounts() throws -> [HostingAccount]
    func credential(for account: HostingAccount) throws -> HostingCredential?
    /// Stores or replaces the account's credential.
    func save(_ credential: HostingCredential, for account: HostingAccount) throws
    func remove(_ account: HostingAccount) throws
}

/// A Keychain error with its `OSStatus`.
public struct KeychainError: Error, Equatable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    /// The status with its Security framework text, such as `-25293 (The user name or passphrase you entered is not correct.)`; names no account.
    public var description: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
        return "\(status) (\(text))"
    }
}

/// Credentials as generic passwords in the login Keychain, one item per account under one service, named `<host>/<login>`, with the credential as JSON.
/// Every failure is logged (category `hosting`) with its `OSStatus` public and the account private.
/// A save replaces the item rather than updating it: an item's access list names the build that created it, so a token kept in an item from an earlier, differently signed build would stay unreadable for this one.
public struct KeychainTokenStore: TokenStore {
    private static let logger = Logger(subsystem: "app.gitbonsai", category: "hosting")
    private let service: String

    public init(service: String = "app.gitbonsai.hosting") {
        self.service = service
    }

    public func accounts() throws -> [HostingAccount] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[CFString: Any]] else { throw failure(status, "list accounts", nil) }
        let dated = items.compactMap { item -> (HostingAccount, Date)? in
            guard let name = item[kSecAttrAccount] as? String, let account = Self.account(named: name) else { return nil }
            return (account, item[kSecAttrCreationDate] as? Date ?? .distantPast)
        }
        return dated.sorted { $0.1 < $1.1 }.map(\.0)
    }

    public func credential(for account: HostingAccount) throws -> HostingCredential? {
        var query = itemQuery(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status, "read token", account) }
        if let credential = try? JSONDecoder().decode(HostingCredential.self, from: data) { return credential }
        // Items from before refresh tokens hold the bare access token; it works until it expires, then the account asks for a new sign-in.
        return String(data: data, encoding: .utf8).map { HostingCredential(accessToken: $0) }
    }

    public func save(_ credential: HostingCredential, for account: HostingAccount) throws {
        let deletion = SecItemDelete(itemQuery(account) as CFDictionary)
        guard deletion == errSecSuccess || deletion == errSecItemNotFound else { throw failure(deletion, "replace token", account) }
        var item = itemQuery(account)
        item[kSecValueData] = try JSONEncoder().encode(credential)
        item[kSecAttrLabel] = "GitBonsai: \(account.id)"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status, "save token", account) }
    }

    public func remove(_ account: HostingAccount) throws {
        let status = SecItemDelete(itemQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status, "remove token", account) }
    }

    private func failure(_ status: OSStatus, _ step: StaticString, _ account: HostingAccount?) -> KeychainError {
        let error = KeychainError(status: status)
        let name = account?.id ?? "-"
        Self.logger.error("Keychain \(step, privacy: .public) failed for \(name, privacy: .private): \(error.description, privacy: .public)")
        return error
    }

    private func itemQuery(_ account: HostingAccount) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account.id,
        ]
    }

    static func account(named name: String) -> HostingAccount? {
        guard let slash = name.firstIndex(of: "/"), let service = HostingService(rawValue: String(name[..<slash])) else { return nil }
        let login = String(name[name.index(after: slash)...])
        return login.isEmpty ? nil : HostingAccount(service: service, login: login)
    }
}
