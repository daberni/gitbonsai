import System
import Foundation
import GitEngine
import XCTest
@testable import GitBonsaiCore

final class RefCatalogTests: XCTestCase {
    private func summary(_ sha: ObjectName, _ subject: String = "", daysAgo: Double = 0) -> CommitSummary {
        CommitSummary(id: sha, date: Date(timeIntervalSince1970: 1_700_000_000 - daysAgo * 86_400), subject: subject)
    }

    private let loginWorktree = Worktree(path: "/wt/login", head: .branch("refs/heads/feature/login", at: "bbbb2222"), isMain: false, repository: Repository(commonDirectory: FilePath("/nonexistent")))

    private func catalog() -> RefCatalog {
        let summaries: [Ref: CommitSummary] = [
            "refs/heads/main": summary("aaaa1111"),
            "refs/heads/feature/login": summary("bbbb2222"),
            "refs/remotes/upstream/main": summary("cccc3333"),
            "refs/remotes/origin/feature/login": summary("bbbb2222"),
            "refs/tags/v1": summary("dddd4444", daysAgo: 10),
            "refs/tags/v2": summary("eeee5555", daysAgo: 1),
        ]
        let refs = RefListing(
            branches: [Branch(ref: "refs/heads/main", commit: "aaaa1111"), Branch(ref: "refs/heads/feature/login", commit: "bbbb2222")],
            remoteTrackingBranches: [RemoteTrackingBranch(ref: "refs/remotes/upstream/main", commit: "cccc3333", remote: "upstream"), RemoteTrackingBranch(ref: "refs/remotes/origin/feature/login", commit: "bbbb2222", remote: "origin")],
            tags: [Tag(ref: "refs/tags/v1", object: "dddd4444", commit: "dddd4444", isAnnotated: false, date: Date(), subject: ""), Tag(ref: "refs/tags/v2", object: "eeee5555", commit: "eeee5555", isAnnotated: false, date: Date(), subject: "")],
            commitSummaries: summaries
        )
        return RefCatalog(refs: refs, current: [.head(branch: .localBranch("main"), commit: summary("aaaa1111")), .commit(summary("ffff6666", "Fix login"))], worktreesByBranch: ["refs/heads/feature/login": loginWorktree])
    }

    func testCatalogOrdersSectionsAndMarksTheCheckedOutBranch() {
        let groups = catalog().groups(matching: "")
        XCTAssertEqual(groups.map(\.section), [.current, .local, .remote("origin"), .remote("upstream"), .tags])
        XCTAssertEqual(groups[1].matches.map(\.item.title), ["feature/login", "main"])
        XCTAssertEqual(groups[1].matches[0].item.kind, .localBranch(isHead: false, worktree: loginWorktree), "a branch checked out in another worktree carries it for its glyph")
        XCTAssertEqual(groups[1].matches[1].item.kind, .localBranch(isHead: true))
        XCTAssertEqual(groups[4].matches.map(\.item.title), ["v2", "v1"], "newest tag first")
        XCTAssertEqual(groups[0].matches[0].item.revision, "aaaa1111")
    }

    func testCatalogFilterHighlightsAndDropsEmptySections() {
        let groups = catalog().groups(matching: "LOGIN")
        XCTAssertEqual(groups.map(\.section), [.current, .local, .remote("origin")])
        XCTAssertEqual(groups[0].matches.map(\.item.title), ["ffff666"], "the selected commit matches by subject")
        XCTAssertEqual(groups[1].matches.first?.titleRanges, [NSRange(location: 8, length: 5)])
        XCTAssertEqual(groups[2].matches.first?.titleRanges, [NSRange(location: 15, length: 5)])
    }

    func testCatalogOffersAResolvedCommitAndSHAPrefixMatches() {
        let resolved = summary("bbbb2222ffff", "some commit")
        let groups = catalog().groups(matching: "bbbb", resolved: resolved)
        XCTAssertEqual(groups.map(\.section), [.local, .remote("origin"), .commit])
        XCTAssertEqual(groups.last?.matches.first?.item.revision, "bbbb2222ffff")
        XCTAssertTrue(RefCatalog.looksLikeSHA("bbbb"))
        XCTAssertFalse(RefCatalog.looksLikeSHA("bbb"))
        XCTAssertFalse(RefCatalog.looksLikeSHA("feature"))
        XCTAssertTrue(catalog().groups(matching: "nothing").isEmpty)
    }
}
