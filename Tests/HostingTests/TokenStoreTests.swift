import Foundation
import Security
import XCTest
@testable import Hosting

/// The Keychain store against a service of its own, never the app's: a save replaces the item, so it belongs to the build that signed in last.
final class KeychainTokenStoreTests: XCTestCase {
    private let account = HostingAccount(service: .gitHub, login: "tester")
    private var service = ""
    private var store: KeychainTokenStore!

    override func setUp() {
        service = "app.gitbonsai.tests.\(UUID().uuidString)"
        store = KeychainTokenStore(service: service)
    }

    override func tearDown() {
        try? store.remove(account)
    }

    func testSaveReplacesTheExistingItem() throws {
        try store.save(HostingCredential(accessToken: "first"), for: account)
        let firstCreated = try creationDate()
        Thread.sleep(forTimeInterval: 1.1)
        let second = HostingCredential(accessToken: "second", refreshToken: "ghr_second", expiresAt: Date(timeIntervalSince1970: 1_000_000))
        try store.save(second, for: account)

        XCTAssertEqual(try store.credential(for: account), second)
        XCTAssertEqual(try store.accounts(), [account])
        // A new item, not an updated one: its creation date moves, and with it the access list of the build that saved it.
        XCTAssertGreaterThan(try creationDate(), firstCreated)
    }

    func testItemWithBareTokenReadsAsCredentialWithoutRefresh() throws {
        var item = query()
        item[kSecValueData] = Data("gho_legacy".utf8)
        XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(try store.credential(for: account), HostingCredential(accessToken: "gho_legacy"))
    }

    private func query() -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account.id]
    }

    private func creationDate() throws -> Date {
        var query = query()
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        return try XCTUnwrap((result as? [CFString: Any])?[kSecAttrCreationDate] as? Date)
    }
}

/// How `HostingAccounts` uses the stored credential: Keychain refusals, refreshes before expiry and after a 401, and one refresh at a time.
final class HostingAccountsCredentialTests: XCTestCase {
    private let me = HostingAccount(service: .gitHub, login: "me")
    private let repository = HostedRepository(host: .gitHub, owner: "me", name: "repo")

    private final class Store: TokenStore, @unchecked Sendable {
        let account: HostingAccount
        var stored: HostingCredential?
        var refuses = false
        private let lock = NSLock()
        init(account: HostingAccount, stored: HostingCredential?) {
            self.account = account
            self.stored = stored
        }
        func accounts() throws -> [HostingAccount] { [account] }
        func credential(for account: HostingAccount) throws -> HostingCredential? {
            if refuses { throw KeychainError(status: errSecAuthFailed) }
            return lock.withLock { stored }
        }
        func save(_ credential: HostingCredential, for account: HostingAccount) throws { lock.withLock { stored = credential } }
        func remove(_ account: HostingAccount) throws { lock.withLock { stored = nil } }
    }

    /// Accepts only `valid`; a refresh spends the refresh token and hands out the next numbered pair.
    private actor Provider: HostingProvider {
        nonisolated var service: HostingService { .gitHub }
        nonisolated var canSignIn: Bool { true }
        var valid: String
        var refreshes = 0
        var refreshFails = false
        init(valid: String) { self.valid = valid }

        nonisolated func startSignIn() async throws -> DeviceAuthorization { throw SignInError.notConfigured }
        nonisolated func credential(for authorization: DeviceAuthorization) async throws -> HostingCredential { throw SignInError.notConfigured }
        nonisolated func login(token: String) async throws -> String { "me" }
        func refresh(_ credential: HostingCredential) async throws -> HostingCredential {
            refreshes += 1
            try await Task.sleep(for: .milliseconds(20))
            if refreshFails { throw HostingError.unauthorized }
            valid = "gho_\(refreshes)"
            return HostingCredential(accessToken: valid, refreshToken: "ghr_\(refreshes)", expiresAt: Date().addingTimeInterval(28800))
        }
        func pullRequests(in repository: HostedRepository, branches: [String], token: String) async throws -> [PullRequest] {
            guard token == valid else { throw HostingError.unauthorized }
            return []
        }
        nonisolated func repositories(token: String) async throws -> [RemoteRepository] { [] }
        nonisolated func authorize(_ request: inout URLRequest, token: String) {}
        func failRefresh() { refreshFails = true }
    }

    func testRefusedKeychainThrowsAndMarksTheAccount() async throws {
        let store = Store(account: me, stored: nil)
        store.refuses = true
        let accounts = HostingAccounts(tokens: store, providers: [Provider(valid: "x")])
        do {
            _ = try await accounts.pullRequests(in: repository, branches: ["main"])
            XCTFail("expected the Keychain's error")
        } catch let error as KeychainError {
            XCTAssertEqual(error.status, errSecAuthFailed)
        }
        let states = await accounts.accounts()
        XCTAssertEqual(states.map(\.state), [.keychainRefused])
    }

    func testExpiringTokenRefreshesOnceForConcurrentRequests() async throws {
        let store = Store(account: me, stored: HostingCredential(accessToken: "gho_old", refreshToken: "ghr_old", expiresAt: Date().addingTimeInterval(10)))
        let provider = Provider(valid: "gho_old")
        let accounts = HostingAccounts(tokens: store, providers: [provider])

        let repository = repository
        async let first = accounts.pullRequests(in: repository, branches: ["main"])
        async let second = accounts.pullRequests(in: repository, branches: ["main"])
        let results = try await [first, second]

        XCTAssertEqual(results.map { $0?.count }, [0, 0])
        let refreshes = await provider.refreshes
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(store.stored?.accessToken, "gho_1")
        XCTAssertEqual(store.stored?.refreshToken, "ghr_1")
        let states = await accounts.accounts()
        XCTAssertEqual(states.map(\.state), [.signedIn])
    }

    func testRefusedTokenRefreshesAndRetries() async throws {
        let store = Store(account: me, stored: HostingCredential(accessToken: "gho_revoked", refreshToken: "ghr_old", expiresAt: Date().addingTimeInterval(3600)))
        let provider = Provider(valid: "nothing yet")
        let accounts = HostingAccounts(tokens: store, providers: [provider])

        let found = try await accounts.pullRequests(in: repository, branches: ["main"])

        XCTAssertEqual(found?.count, 0)
        XCTAssertEqual(store.stored?.accessToken, "gho_1")
    }

    func testFailedRefreshAsksForSignIn() async throws {
        let store = Store(account: me, stored: HostingCredential(accessToken: "gho_old", refreshToken: "ghr_spent", expiresAt: Date().addingTimeInterval(-60)))
        let provider = Provider(valid: "gho_old")
        await provider.failRefresh()
        let accounts = HostingAccounts(tokens: store, providers: [provider])

        let found = try await accounts.pullRequests(in: repository, branches: ["main"])

        XCTAssertNil(found)
        let states = await accounts.accounts()
        XCTAssertEqual(states.map(\.state), [.expired])
    }
}
