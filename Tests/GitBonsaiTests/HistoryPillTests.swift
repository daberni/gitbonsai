import System
import XCTest
import GitEngine
import Hosting
@testable import GitBonsai
@testable import GitBonsaiCore

/// The first glyph of a history label says where its branch is checked out, with the same glyphs as the sidebar.
@MainActor
final class HistoryPillTests: XCTestCase {
    private func worktree(_ path: String, branch: String, isMain: Bool) -> Worktree {
        Worktree(path: FilePath(path), head: .branch(.localBranch(branch), at: ObjectName("sha-" + branch)), isMain: isMain, repository: Repository(commonDirectory: FilePath("/nonexistent")))
    }

    private func glyphs(_ branch: String, checkedOut: String?, current: Worktree?, elsewhere: [Ref: Worktree] = [:], detached: Bool = false) -> [Glyph] {
        let listing = RefListing(branches: [Branch(ref: .localBranch(branch), commit: ObjectName("sha-" + branch))])
        let listed = ([current].compactMap { $0 } + elsewhere.values).map { WorktreeInfo(worktree: $0, status: nil) }
        let worktrees = RepositorySnapshot(refs: RefListing(), stashes: [], worktrees: listed)
        let pills = PillModel.pills(for: [.localBranch(branch)], in: listing, checkedOut: checkedOut.map { .localBranch($0) }, snapshot: worktrees, current: current, at: ObjectName("sha-" + branch), detachedHead: detached)
        return pills.first?.glyphs ?? []
    }

    func testCheckedOutBranchKeepsItsWorktreeGlyph() {
        XCTAssertEqual(glyphs("main", checkedOut: "main", current: worktree("/repo", branch: "main", isMain: true)), [.check, .bonsaiMain])
        XCTAssertEqual(glyphs("task", checkedOut: "task", current: worktree("/wt/task", branch: "task", isMain: false)), [.check, .bonsaiLinked])
    }

    func testBranchInAnotherWorktreeShowsThatWorktree() {
        let main = worktree("/repo", branch: "main", isMain: true)
        let linked = worktree("/wt/task", branch: "task", isMain: false)
        XCTAssertEqual(glyphs("main", checkedOut: "task", current: linked, elsewhere: [.localBranch("main"): main]), [.bonsaiMain])
        XCTAssertEqual(glyphs("task", checkedOut: "main", current: main, elsewhere: [.localBranch("task"): linked]), [.bonsaiLinked])
        XCTAssertEqual(glyphs("other", checkedOut: "main", current: main, elsewhere: [.localBranch("task"): linked]), [.laptop])
    }
}

/// Expanding a row's labels on hover keeps every name where the row draws it.
@MainActor
final class RefOverlayLayoutTests: XCTestCase {
    func testExpandedPillStartsWhereTheRowsPillStartsNearTheLeftEdge() {
        let pill = PillModel(name: "migration/attachment-upload-improvements", glyphs: [.cloud], isHead: false, ref: .branch("origin/migration/attachment-upload-improvements"))
        let visible = CGRect(x: 0, y: 0, width: 800, height: 400)
        let rowLeft = Theme.Pill.padding
        let content = RefOverlayView.layout([pill], row: 0, rowRect: CGRect(x: 0, y: 0, width: 800, height: 24), anchorRight: 200, anchorLeft: rowLeft, visible: visible, strand: .gray)
        XCTAssertEqual(content.placements.first?.rect.minX, rowLeft)
    }

    func testLongPullRequestTitleIsCutInsteadOfMovingTheName() {
        let title = String(repeating: "Restore useful anchors on the migrated pages ", count: 4)
        let pullRequest = PullRequest(number: 1178, title: title, url: URL(string: "https://github.com/o/r/pull/1178")!, state: .open, head: PullRequest.Head(owner: "o", branch: "fix/anchors"))
        let pill = PillModel(name: "fix/anchors", glyphs: [.cloud], isHead: false, ref: .branch("origin/fix/anchors"), pullRequest: pullRequest)
        let rowLeft: CGFloat = 40
        let content = RefOverlayView.layout([pill], row: 0, rowRect: CGRect(x: 0, y: 0, width: 800, height: 24), anchorRight: 200, anchorLeft: rowLeft, visible: CGRect(x: 0, y: 0, width: 800, height: 400), strand: .gray)
        XCTAssertFalse(content.isWrapped)
        XCTAssertEqual(content.placements.first?.rect.minX, rowLeft)
        XCTAssertLessThanOrEqual(content.card.width, Theme.RefOverlay.maxWidth)
    }

    func testExpandedPillOnTheFirstRowStaysOnTheRow() {
        let pill = PillModel(name: "migration/attachment-upload-improvements", glyphs: [.cloud], isHead: false, ref: .branch("origin/migration/attachment-upload-improvements"))
        let row = CGRect(x: 0, y: 0, width: 800, height: 24)
        let content = RefOverlayView.layout([pill], row: 0, rowRect: row, anchorRight: 200, anchorLeft: 40, visible: CGRect(x: 0, y: 0, width: 800, height: 400), strand: .gray)
        XCTAssertEqual(content.placements.first?.rect.midY, row.midY)
    }
}
