import GitBonsaiTestSupport
import Foundation
import XCTest
import GraphLayout
@testable import GitEngine

final class RefsTests: XCTestCase {
    func testBranchesRemoteTrackingBranchesAndTagsWithUpstream() async throws {
        let remote = try FixtureRepo(name: "remote")
        defer { remote.remove() }
        let remoteFirst = try remote.commit("remote one")
        try remote.commit("remote two")

        let fixture = try FixtureRepo(name: "local")
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        try fixture.git("update-ref", "refs/remotes/origin/release/HEAD", remoteFirst)
        try fixture.git("checkout", "-q", "-b", "main", "--track", "origin/main")
        try fixture.git("reset", "-q", "--hard", remoteFirst)
        let local = try fixture.commit("local only", file: "local.txt")
        try fixture.git("tag", "-a", "v1.0", "-m", "release", remoteFirst)
        try fixture.git("tag", "light", local)
        try fixture.git("branch", "feature")

        let refs = try await fixture.worktree.repository.refListing()

        let main = try XCTUnwrap(refs.branch("refs/heads/main"))
        XCTAssertEqual(main.name, "main")
        XCTAssertEqual(main.commit, local)
        XCTAssertEqual(main.upstream?.trackingBranch, .remoteBranch("main", on: "origin"))
        XCTAssertEqual(main.ahead, 1)
        XCTAssertEqual(main.behind, 1)

        let feature = try XCTUnwrap(refs.branch("refs/heads/feature"))
        XCTAssertNil(feature.upstream)
        XCTAssertNil(feature.ahead)

        let originMain = try XCTUnwrap(refs.remoteTrackingBranch("refs/remotes/origin/main"))
        XCTAssertEqual(originMain.remote, "origin")
        XCTAssertEqual(originMain.name, "origin/main")
        XCTAssertEqual(originMain.branchOnRemote, "refs/heads/main")
        XCTAssertNil(refs.remoteTrackingBranch("refs/remotes/origin/HEAD"), "the remote's alias for its default branch is no branch")
        XCTAssertNotNil(refs.remoteTrackingBranch("refs/remotes/origin/release/HEAD"), "a branch whose last name part is HEAD stays")

        let annotated = try XCTUnwrap(refs.tag("refs/tags/v1.0"))
        XCTAssertTrue(annotated.isAnnotated)
        XCTAssertEqual(annotated.commit, remoteFirst, "annotated tags report the peeled commit")

        let lightweight = try XCTUnwrap(refs.tag("refs/tags/light"))
        XCTAssertEqual(lightweight.commit, local)
    }

    func testTrackParsing() {
        XCTAssertEqual(RefsParser.parseTrack("[ahead 3, behind 2]").0, 3)
        XCTAssertEqual(RefsParser.parseTrack("[ahead 3, behind 2]").1, 2)
        XCTAssertEqual(RefsParser.parseTrack("[behind 5]").0, 0)
        XCTAssertEqual(RefsParser.parseTrack("[behind 5]").1, 5)
        XCTAssertNil(RefsParser.parseTrack("[gone]").0)
        XCTAssertNil(RefsParser.parseTrack("").1)
        XCTAssertEqual(RefsParser.parseTrack("[ahead 4]").0, 4)
        XCTAssertEqual(RefsParser.parseTrack("[ahead 4]").1, 0)
    }

    /// The sidebar shows ahead and behind on every local branch from the one `for-each-ref` call, including branches that are not checked out.
    func testAheadAndBehindOfEveryTrackingBranch() async throws {
        let remote = try FixtureRepo(name: "remote")
        defer { remote.remove() }
        let base = try remote.commit("base")
        try remote.git("branch", "feature")
        try remote.commit("remote main")
        let fixture = try FixtureRepo(name: "local")
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("checkout", "-q", "-b", "main", "--track", "origin/main")
        try fixture.git("branch", "--track", "stale", "origin/main")
        try fixture.git("reset", "-q", "--hard", base)
        try fixture.git("checkout", "-q", "-b", "feature", "--track", "origin/feature")
        try fixture.commit("one", file: "a.txt")
        try fixture.commit("two", file: "b.txt")
        try fixture.git("branch", "--track", "even", "origin/main")

        let refs = Dictionary(uniqueKeysWithValues: try await fixture.worktree.repository.refListing().branches.map { ($0.name, $0) })

        XCTAssertEqual(refs["main"].map { [$0.ahead, $0.behind] }, [0, 1])
        XCTAssertEqual(refs["feature"].map { [$0.ahead, $0.behind] }, [2, 0])
        XCTAssertEqual(refs["stale"]?.upstream?.trackingBranch, .remoteBranch("main", on: "origin"))
        XCTAssertEqual(refs["even"].map { [$0.ahead, $0.behind] }, [0, 0], "git reports nothing for a branch even with its upstream")
    }

    /// A remote's symbolic `HEAD` would count its default branch twice; a real branch that happens to be named `HEAD` stays, and tags and branches without the commit are left out.
    func testBranchesContainingCommit() async throws {
        let remote = try FixtureRepo(name: "remote")
        defer { remote.remove() }
        let first = try remote.commit("one")
        try remote.commit("two")

        let fixture = try FixtureRepo(name: "local")
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        try fixture.git("update-ref", "refs/remotes/origin/release/HEAD", first)
        try fixture.git("checkout", "-q", "-b", "main", "--track", "origin/main")
        let local = try fixture.commit("local only", file: "local.txt")
        try fixture.git("branch", "old", first)
        try fixture.git("tag", "v1", local)

        let repository = fixture.worktree.repository
        let containingFirst = try await repository.branches(containing: first)
        XCTAssertEqual(containingFirst.map(\.rawValue), ["refs/heads/main", "refs/heads/old", "refs/remotes/origin/main", "refs/remotes/origin/release/HEAD"])
        let containingLocal = try await repository.branches(containing: local)
        XCTAssertEqual(containingLocal, [.localBranch("main")])
    }
}

final class RefSelectionTests: XCTestCase {
    var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo(name: "ref-selection")
        try fixture.commit("one")
    }

    override func tearDown() {
        fixture.remove()
    }

    /// Tools such as Codex or jj keep snapshots under their own namespaces; they are not branches or tags and get no pill.
    func testToolRefsAreLeftOut() async throws {
        try fixture.git("update-ref", "refs/codex/snapshot", "HEAD")
        try fixture.git("update-ref", "refs/notes/commits", "HEAD")
        try fixture.write("file.txt", "changed\n")
        try fixture.git("stash", "push", "-q")

        let names = try await fixture.worktree.repository.refListing().refs
        XCTAssertEqual(names, ["refs/heads/main"])
    }

    /// Tags of a tree or a blob are no commits; as history tips they were never loaded and made every refresh read the whole log again.
    func testTagsOfTreesAndBlobsAreLeftOutOfRefsTagsAndTheRefreshPlan() async throws {
        let tree = try fixture.objectName("HEAD^{tree}")
        let blob = try fixture.objectName("HEAD:file.txt")
        try fixture.git("tag", "light-tree", tree)
        try fixture.git("tag", "-a", "annotated-blob", "-m", "blob", blob)
        try fixture.git("tag", "release")
        let worktree = fixture.worktree
        let repository = worktree.repository

        let refs = try await repository.refListing()
        XCTAssertEqual(refs.tags.map(\.name), ["release"])
        let tags = try await repository.refListing().tags
        XCTAssertEqual(tags.map(\.name), ["release"])
        let commits = try await worktree.collectLog()
        let tips = HistoryRefresh.tips(refs: refs, head: commits.first?.id, stashCommits: [], worktreeHeads: [])
        XCTAssertEqual(HistoryRefresh.plan(loaded: commits, tips: tips), .keep(dropping: []))
    }
}

final class SHA256Tests: XCTestCase {
    func testLogRefsAndStatusReadA256BitRepository() async throws {
        let fixture = try FixtureRepo(name: "sha256", objectFormat: "sha256")
        defer { fixture.remove() }
        let first = try fixture.commit("one")
        let second = try fixture.commit("two")
        XCTAssertEqual(second.rawValue.count, 64)
        let worktree = fixture.worktree
        let repository = worktree.repository

        let commits = try await worktree.collectLog()
        XCTAssertEqual(commits.map(\.id), [second, first])
        XCTAssertEqual(commits.first?.parents, [first])
        let refs = try await repository.refListing()
        XCTAssertEqual(refs.branches.first?.commit, second)
    }
}
