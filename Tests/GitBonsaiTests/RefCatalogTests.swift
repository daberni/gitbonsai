import Foundation
import GitEngine
import XCTest
@testable import GitBonsai

final class RefCatalogTests: XCTestCase {
    private func summary(_ sha: ObjectName, _ subject: String = "", daysAgo: Double = 0) -> CommitSummary {
        CommitSummary(sha: sha, date: Date(timeIntervalSince1970: 1_700_000_000 - daysAgo * 86_400), subject: subject)
    }

    private func catalog() -> RefCatalog {
        let tips = [
            RefTip(ref: "refs/heads/main", commit: summary("aaaa1111")),
            RefTip(ref: "refs/heads/feature/login", commit: summary("bbbb2222")),
            RefTip(ref: "refs/remotes/upstream/main", commit: summary("cccc3333")),
            RefTip(ref: "refs/remotes/origin/feature/login", commit: summary("bbbb2222")),
            RefTip(ref: "refs/tags/v1", commit: summary("dddd4444", daysAgo: 10)),
            RefTip(ref: "refs/tags/v2", commit: summary("eeee5555", daysAgo: 1)),
        ]
        return RefCatalog(tips: tips, current: [.head(branch: .localBranch("main"), commit: summary("aaaa1111")), .commit(summary("ffff6666", "Fix login"))])
    }

    func testCatalogOrdersSectionsAndMarksTheCheckedOutBranch() {
        let groups = catalog().groups(matching: "")
        XCTAssertEqual(groups.map(\.section), [.current, .local, .remote("origin"), .remote("upstream"), .tags])
        XCTAssertEqual(groups[1].matches.map(\.item.title), ["feature/login", "main"])
        XCTAssertEqual(groups[1].matches[1].item.kind, .localBranch(isHead: true))
        XCTAssertEqual(groups[4].matches.map(\.item.title), ["v2", "v1"], "newest tag first")
        XCTAssertEqual(groups[0].matches[0].item.revision, "HEAD")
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
