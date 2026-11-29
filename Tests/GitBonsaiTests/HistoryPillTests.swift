import XCTest
import GitEngine
@testable import GitBonsai

/// The first glyph of a history label says where its branch is checked out, with the same glyphs as the sidebar.
@MainActor
final class HistoryPillTests: XCTestCase {
    private func worktree(_ path: String, branch: String, isMain: Bool) -> Worktree {
        Worktree(path: path, head: .branch(.localBranch(branch), at: ObjectName("sha-" + branch)), isMain: isMain, repository: Repository(commonDirectory: "/nonexistent"))
    }

    private func glyphs(_ branch: String, checkedOut: String?, current: Worktree?, elsewhere: [Ref: Worktree] = [:], detached: Bool = false) -> [Glyph] {
        let listing = RefListing(branches: [Branch(ref: .localBranch(branch), commit: ObjectName("sha-" + branch))])
        let pills = HistoryRowModel.pills(for: [.localBranch(branch)], in: listing, checkedOut: checkedOut.map { .localBranch($0) }, in: current, branchesElsewhere: elsewhere, detachedHead: detached, detachedWorktrees: [])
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
