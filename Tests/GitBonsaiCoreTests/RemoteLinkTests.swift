import Foundation
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Which remote a commit or branch link points to.
@MainActor
final class RemoteLinkTests: XCTestCase {
    /// `origin` is a fork, `upstream` the project, `local` no hosting service; the current branch tracks `upstream`.
    private func fixture() throws -> (FixtureRepo, base: ObjectName, ownCommit: ObjectName) {
        let repo = try FixtureRepo()
        let base = try repo.commit("Plant the seed")
        _ = try repo.git(["checkout", "-q", "-b", "feature/größe"])
        let own = try repo.commit("Grow")
        _ = try repo.git(["remote", "add", "origin", "git@github.com:me/app.git"])
        _ = try repo.git(["remote", "add", "upstream", "https://github.com/acme/app.git"])
        _ = try repo.git(["remote", "add", "local", "/srv/git/app.git"])
        _ = try repo.git(["update-ref", "refs/remotes/upstream/main", "main"])
        _ = try repo.git(["update-ref", "refs/remotes/origin/feature/größe", "feature/größe"])
        _ = try repo.git(["update-ref", "refs/remotes/local/feature/größe", "feature/größe"])
        _ = try repo.git(["branch", "-q", "--set-upstream-to=upstream/main", "feature/größe"])
        return (repo, base, own)
    }

    /// The commits that remote-tracking branches contain, in the loaded history: upstream first as the current branch's remote, a local remote never.
    func testCommitLinksListTheRemotesThatContainIt() async throws {
        let (repo, base, own) = try fixture()
        _ = try repo.git(["checkout", "-q", "main"])
        let unpushed = try repo.commit("Not pushed")
        _ = try repo.git(["checkout", "-q", "feature/größe"])
        let loaded = try await LoadedRepository(repo)
        let links = RemoteLinkUseCase(context: loaded.context)
        XCTAssertEqual(links.commitService, .gitHub)
        XCTAssertEqual(links.commitLinks(for: base).map(\.remote.name), ["upstream", "origin"])
        XCTAssertEqual(links.commitLinks(for: base).first?.link.url.absoluteString, "https://github.com/acme/app/commit/\(base.rawValue)")
        XCTAssertEqual(links.commitLinks(for: own).map(\.link.url.absoluteString), ["https://github.com/me/app/commit/\(own.rawValue)"])
        XCTAssertEqual(links.commitLinks(for: unpushed), [])
    }

    func testBranchLinksFollowTheRemote() async throws {
        let (repo, _, _) = try fixture()
        let loaded = try await LoadedRepository(repo)
        let links = RemoteLinkUseCase(context: loaded.context)
        XCTAssertEqual(links.branchLink(for: .localBranch("feature/größe"))?.url.absoluteString, "https://github.com/acme/app/tree/main")
        XCTAssertEqual(links.branchLink(for: .remoteBranch("feature/größe", on: Remote("origin")))?.url.absoluteString, "https://github.com/me/app/tree/feature/gr%C3%B6%C3%9Fe")
        XCTAssertNil(links.branchLink(for: .remoteBranch("feature/größe", on: Remote("local"))))
        XCTAssertNil(links.branchLink(for: .localBranch("main")))
    }
}
