import Foundation
import Security

/// Where account tokens are kept. The accounts are the stored tokens: no second list in files or defaults that could disagree.
public protocol TokenStore: Sendable {
    /// The accounts with a stored token, in the order they signed in.
    func accounts() throws -> [HostingAccount]
    func token(for account: HostingAccount) throws -> String?
    /// Stores or replaces the account's token.
    func save(_ token: String, for account: HostingAccount) throws
    func remove(_ account: HostingAccount) throws
}

/// A Keychain error with its `OSStatus`.
public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Tokens as generic passwords in the login Keychain, one item per account under one service, named `<host>/<login>`.
public struct KeychainTokenStore: TokenStore {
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
        guard status == errSecSuccess, let items = result as? [[CFString: Any]] else { throw KeychainError(status: status) }
        let dated = items.compactMap { item -> (HostingAccount, Date)? in
            guard let name = item[kSecAttrAccount] as? String, let account = Self.account(named: name) else { return nil }
            return (account, item[kSecAttrCreationDate] as? Date ?? .distantPast)
        }
        return dated.sorted { $0.1 < $1.1 }.map(\.0)
    }

    public func token(for account: HostingAccount) throws -> String? {
        var query = itemQuery(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String, for account: HostingAccount) throws {
        let data = Data(token.utf8)
        let update = SecItemUpdate(itemQuery(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var item = itemQuery(account)
        item[kSecValueData] = data
        item[kSecAttrLabel] = "GitBonsai: \(account.id)"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func remove(_ account: HostingAccount) throws {
        let status = SecItemDelete(itemQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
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
