import Foundation
import XCTest
@testable import Hosting

/// The repository list of an account across pages, as `GET /user/repos` answers it.
final class GitHubRepositoryListingTests: XCTestCase {
    private final class Pages: HTTPTransport, @unchecked Sendable {
        var requests: [URL] = []
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            requests.append(url)
            let second = url.absoluteString.contains("page=2")
            let body = second
                ? #"[{"name":"site","owner":{"login":"acme"},"clone_url":"https://github.com/acme/site.git","ssh_url":"git@github.com:acme/site.git","private":true,"description":null}]"#
                : #"[{"name":"dotfiles","owner":{"login":"me"},"clone_url":"https://github.com/me/dotfiles.git","ssh_url":"git@github.com:me/dotfiles.git","private":false,"description":"Mine"},{"name":"broken"}]"#
            let link = second ? nil : #"<https://api.github.com/user/repos?per_page=100&page=2>; rel="next", <https://api.github.com/user/repos?per_page=100&page=2>; rel="last""#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: link.map { ["Link": $0] })!)
        }
    }

    func testFollowsTheNextPagesAndSkipsIncompleteEntries() async throws {
        let pages = Pages()
        let repositories = try await GitHubProvider(transport: pages, clientID: "id").repositories(token: "t")
        XCTAssertEqual(repositories.map(\.fullName), ["me/dotfiles", "acme/site"])
        XCTAssertEqual(repositories.map(\.isPrivate), [false, true])
        XCTAssertEqual(repositories.first?.cloneURL, "https://github.com/me/dotfiles.git")
        XCTAssertEqual(pages.requests.count, 2)
        XCTAssertTrue(pages.requests[0].absoluteString.contains("affiliation=owner,collaborator,organization_member"))
    }

    func testNoNextLinkEndsTheList() {
        XCTAssertNil(GitHubRepositoryListing.nextPage(#"<https://api.github.com/user/repos?page=1>; rel="prev""#))
        XCTAssertNil(GitHubRepositoryListing.nextPage(nil))
    }
}

final class RemoteRepositorySearchTests: XCTestCase {
    private func repository(_ owner: String, _ name: String) -> RemoteRepository {
        RemoteRepository(owner: owner, name: name, cloneURL: "https://github.com/\(owner)/\(name).git", sshURL: "git@github.com:\(owner)/\(name).git", isPrivate: false, summary: nil)
    }

    func testNamesStartingWithTheQueryComeFirstThenContainingThenOwners() {
        let all = [repository("bonsai", "tools"), repository("acme", "my-bonsai"), repository("acme", "bonsai-app"), repository("acme", "web")]
        let found = RemoteRepository.search(all, for: "bonsai", limit: 10)
        XCTAssertEqual(found.map(\.fullName), ["acme/bonsai-app", "acme/my-bonsai", "bonsai/tools"])
    }

    func testAnEmptyQueryKeepsTheServiceOrderUpToTheLimit() {
        let all = [repository("a", "one"), repository("a", "two"), repository("a", "three")]
        XCTAssertEqual(RemoteRepository.search(all, for: " ", limit: 2).map(\.name), ["one", "two"])
    }
}
