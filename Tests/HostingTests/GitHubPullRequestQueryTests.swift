import Foundation
import XCTest
@testable import Hosting

final class GitHubPullRequestQueryTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/GitHub")))
    }

    func testStatesOfEveryKindOfPullRequest() throws {
        let pullRequests = try GitHubPullRequestQuery.parse(fixture("pull-requests"))
        let states = Dictionary(uniqueKeysWithValues: pullRequests.map { ($0.number, $0.state) })
        XCTAssertEqual(states, [12: .draft, 9: .merged, 15: .checksFailed, 16: .conflicts, 17: .checksPending, 3: .closed])
    }

    func testHeadIsBranchOnItsOwner() throws {
        let pullRequests = try GitHubPullRequestQuery.parse(fixture("pull-requests"))
        let fix = try XCTUnwrap(pullRequests.first { $0.number == 15 })
        XCTAssertEqual(fix.head, PullRequest.Head(owner: "Someone", branch: "fix-crash"))
        XCTAssertEqual(fix.url, URL(string: "https://github.com/acme/app/pull/15"))
        XCTAssertEqual(fix.title, "Fix crash")
    }

    /// No branch here can be the head of a pull request whose fork was deleted.
    func testPullRequestFromDeletedForkIsLeftOut() throws {
        let pullRequests = try GitHubPullRequestQuery.parse(fixture("pull-requests"))
        XCTAssertFalse(pullRequests.contains { $0.number == 2 })
    }

    func testBranchesWithoutPullRequests() throws {
        XCTAssertEqual(try GitHubPullRequestQuery.parse(fixture("no-pull-requests")), [])
    }

    func testRepositoryTheAccountCannotSee() throws {
        XCTAssertThrowsError(try GitHubPullRequestQuery.parse(fixture("not-found"))) { error in
            XCTAssertEqual(error as? HostingError, .notFound)
        }
    }

    /// A draft shows as draft even with conflicts and failing checks; conflicts come before checks.
    func testWhatHoldsAnOpenPullRequestUpFirst() {
        XCTAssertEqual(GitHubPullRequestQuery.state(of: "OPEN", isDraft: true, mergeable: "CONFLICTING", checks: "FAILURE"), .draft)
        XCTAssertEqual(GitHubPullRequestQuery.state(of: "OPEN", isDraft: false, mergeable: "CONFLICTING", checks: "FAILURE"), .conflicts)
        XCTAssertEqual(GitHubPullRequestQuery.state(of: "OPEN", isDraft: false, mergeable: "UNKNOWN", checks: "ERROR"), .checksFailed)
        XCTAssertEqual(GitHubPullRequestQuery.state(of: "OPEN", isDraft: false, mergeable: "MERGEABLE", checks: nil), .open)
        XCTAssertEqual(GitHubPullRequestQuery.state(of: "MERGED", isDraft: false, mergeable: "UNKNOWN", checks: "FAILURE"), .merged)
    }

    /// Branch names go in as variables, so quotes and braces in them cannot break the query.
    func testBranchNamesTravelAsVariables() throws {
        let body = GitHubPullRequestQuery.body(owner: "acme", name: "app", branches: ["a\"b", "c{d}"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let variables = try XCTUnwrap(object["variables"] as? [String: String])
        XCTAssertEqual(variables, ["owner": "acme", "name": "app", "b0": "a\"b", "b1": "c{d}"])
        let query = try XCTUnwrap(object["query"] as? String)
        XCTAssertFalse(query.contains("a\"b"))
        XCTAssertTrue(query.contains("b1: pullRequests(headRefName: $b1"))
    }
}

final class HostingAccountTests: XCTestCase {
    private let me = HostingAccount(service: .gitHub, login: "me")
    private let work = HostingAccount(service: .gitHub, login: "Acme")

    func testAccountNamedLikeTheOwnerWins() {
        let repository = HostedRepository(host: .gitHub, owner: "acme", name: "app")
        XCTAssertEqual(HostingAccount.account(for: repository, among: [me, work]), work)
    }

    func testFirstSignedInServesOtherOwners() {
        let repository = HostedRepository(host: .gitHub, owner: "someorg", name: "app")
        XCTAssertEqual(HostingAccount.account(for: repository, among: [me, work]), me)
        XCTAssertNil(HostingAccount.account(for: repository, among: []))
    }

    func testRepositoryFromRemoteURLs() {
        XCTAssertEqual(HostedRepository(remoteURL: "git@github.com:acme/app.git"), HostedRepository(host: .gitHub, owner: "acme", name: "app"))
        XCTAssertEqual(HostedRepository(remoteURL: "https://github.com/acme/app"), HostedRepository(host: .gitHub, owner: "acme", name: "app"))
        XCTAssertNil(HostedRepository(remoteURL: "git@gitlab.com:acme/app.git"))
        XCTAssertNil(HostedRepository(remoteURL: "/Users/me/repos/app"))
    }

    func testKeychainItemNames() {
        XCTAssertEqual(KeychainTokenStore.account(named: "github.com/me"), me)
        XCTAssertNil(KeychainTokenStore.account(named: "example.com/me"))
        XCTAssertNil(KeychainTokenStore.account(named: "github.com/"))
    }
}

/// The device flow against scripted answers: pending, slow down, then the token.
final class GitHubDeviceFlowTests: XCTestCase {
    private final class Script: HTTPTransport, @unchecked Sendable {
        var answers: [String]
        var requests: [URLRequest] = []
        init(_ answers: [String]) { self.answers = answers }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let body = answers.removeFirst()
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testPollsUntilAuthorized() async throws {
        let script = Script([
            #"{"device_code":"dc","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#,
            #"{"error":"authorization_pending"}"#,
            #"{"error":"slow_down","interval":10}"#,
            #"{"access_token":"gho_x","expires_in":28800,"refresh_token":"ghr_x","refresh_token_expires_in":15897600,"token_type":"bearer","scope":"repo"}"#,
        ])
        let waits = Waits()
        let flow = GitHubDeviceFlow(transport: script, clientID: "id", sleep: { await waits.add($0) })
        let authorization = try await flow.start()
        XCTAssertEqual(authorization.userCode, "ABCD-1234")
        let credential = try await flow.credential(for: authorization, now: { Date(timeIntervalSince1970: 0) })
        XCTAssertEqual(credential, HostingCredential(accessToken: "gho_x", refreshToken: "ghr_x", expiresAt: Date(timeIntervalSince1970: 28800)))
        let recorded = await waits.all
        XCTAssertEqual(recorded, [.seconds(5), .seconds(5), .seconds(10)])
    }

    func testDeniedInTheBrowser() async throws {
        let script = Script([
            #"{"device_code":"dc","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#,
            #"{"error":"access_denied"}"#,
        ])
        let flow = GitHubDeviceFlow(transport: script, clientID: "id", sleep: { _ in })
        let authorization = try await flow.start()
        do {
            _ = try await flow.credential(for: authorization)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? SignInError, .denied)
        }
    }

    func testRefreshSendsTheRefreshTokenWithoutSecret() async throws {
        let script = Script([#"{"access_token":"gho_new","expires_in":28800,"refresh_token":"ghr_new","token_type":"bearer"}"#])
        let flow = GitHubDeviceFlow(transport: script, clientID: "id", sleep: { _ in })
        let credential = try await flow.refresh("ghr_old", now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(credential, HostingCredential(accessToken: "gho_new", refreshToken: "ghr_new", expiresAt: Date(timeIntervalSince1970: 28800)))
        let body = String(decoding: try XCTUnwrap(script.requests.first?.httpBody), as: UTF8.self)
        XCTAssertEqual(body, "client_id=id&grant_type=refresh_token&refresh_token=ghr_old")
    }

    func testSpentRefreshTokenIsUnauthorized() async throws {
        let script = Script([#"{"error":"bad_refresh_token","error_description":"The refresh token passed is incorrect or expired."}"#])
        let flow = GitHubDeviceFlow(transport: script, clientID: "id", sleep: { _ in })
        do {
            _ = try await flow.refresh("ghr_old")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? HostingError, .unauthorized)
        }
    }

    private actor Waits {
        var all: [Duration] = []
        func add(_ duration: Duration) { all.append(duration) }
    }
}
