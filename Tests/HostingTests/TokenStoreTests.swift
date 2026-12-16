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
        try store.save("first", for: account)
        let firstCreated = try creationDate()
        Thread.sleep(forTimeInterval: 1.1)
        try store.save("second", for: account)

        XCTAssertEqual(try store.token(for: account), "second")
        XCTAssertEqual(try store.accounts(), [account])
        // A new item, not an updated one: its creation date moves, and with it the access list of the build that saved it.
        XCTAssertGreaterThan(try creationDate(), firstCreated)
    }

    private func creationDate() throws -> Date {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account.id, kSecReturnAttributes: true]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        return try XCTUnwrap((result as? [CFString: Any])?[kSecAttrCreationDate] as? Date)
    }
}

/// A Keychain that lists the account but refuses its token must not look like "no account".
final class HostingAccountsKeychainTests: XCTestCase {
    private struct RefusingStore: TokenStore {
        let account: HostingAccount
        func accounts() throws -> [HostingAccount] { [account] }
        func token(for account: HostingAccount) throws -> String? { throw KeychainError(status: errSecAuthFailed) }
        func save(_ token: String, for account: HostingAccount) throws {}
        func remove(_ account: HostingAccount) throws {}
    }

    private struct UnusedProvider: HostingProvider {
        var service: HostingService { .gitHub }
        var canSignIn: Bool { true }
        func startSignIn() async throws -> DeviceAuthorization { throw SignInError.notConfigured }
        func token(for authorization: DeviceAuthorization) async throws -> String { throw SignInError.notConfigured }
        func login(token: String) async throws -> String { throw SignInError.notConfigured }
        func pullRequests(in repository: HostedRepository, branches: [String], token: String) async throws -> [PullRequest] { XCTFail("no token, no request"); return [] }
        func repositories(token: String) async throws -> [RemoteRepository] { XCTFail("no token, no request"); return [] }
        func authorize(_ request: inout URLRequest, token: String) {}
    }

    func testRefusedTokenThrowsAndMarksTheAccount() async throws {
        let me = HostingAccount(service: .gitHub, login: "me")
        let accounts = HostingAccounts(tokens: RefusingStore(account: me), providers: [UnusedProvider()])
        let repository = HostedRepository(host: .gitHub, owner: "me", name: "repo")

        do {
            _ = try await accounts.pullRequests(in: repository, branches: ["main"])
            XCTFail("expected the Keychain's error")
        } catch let error as KeychainError {
            XCTAssertEqual(error.status, errSecAuthFailed)
        }
        let states = await accounts.accounts()
        XCTAssertEqual(states.map(\.account), [me])
        XCTAssertEqual(states.map(\.state), [.keychainRefused])
    }
}
