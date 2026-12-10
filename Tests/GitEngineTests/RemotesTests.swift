import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class RemotesTests: XCTestCase {
    /// A name may contain dots, and a remote with several URLs keeps its first.
    func testRemotesInConfigurationOrderWithTheirFirstURL() async throws {
        let repo = try FixtureRepo(name: "remote-urls")
        defer { repo.remove() }
        try repo.commit("first")
        try repo.git("remote", "add", "upstream", "https://github.com/owner/project.git")
        try repo.git("remote", "add", "my.fork", "git@github.com:me/project.git")
        try repo.git("remote", "set-url", "--add", "my.fork", "git@example.com:mirror.git")
        try repo.git("config", "remote.nourl.fetch", "+refs/heads/*:refs/remotes/nourl/*")

        let remotes = try await repo.worktree.repository.remotes()
        XCTAssertEqual(remotes, [Remote("upstream", url: "https://github.com/owner/project.git"), Remote("my.fork", url: "git@github.com:me/project.git"), Remote("nourl", url: nil)])
    }

    func testNoRemotes() async throws {
        let repo = try FixtureRepo(name: "remote-urls-none")
        defer { repo.remove() }
        try repo.commit("first")

        let remotes = try await repo.worktree.repository.remotes()
        XCTAssertEqual(remotes, [])
    }
}
