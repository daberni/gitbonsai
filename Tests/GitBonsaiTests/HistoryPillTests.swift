import System
import XCTest
import GitEngine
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
