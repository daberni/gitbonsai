import System
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// The lookups a snapshot derives: which worktree has which branch or detached HEAD, and which listed worktree a folder is.
final class RepositorySnapshotTests: XCTestCase {
    private let repository = Repository(commonDirectory: FilePath("/nonexistent"))

    private func info(_ path: String, _ head: Worktree.Head?, isMain: Bool = false, isPrunable: Bool = false) -> WorktreeInfo {
        WorktreeInfo(worktree: Worktree(path: FilePath(path), head: head, isMain: isMain, isPrunable: isPrunable, repository: repository), status: nil)
    }

    private func snapshot(_ worktrees: [WorktreeInfo]) -> RepositorySnapshot {
        RepositorySnapshot(refs: RefListing(), stashes: [], worktrees: worktrees)
    }

    private var list: [WorktreeInfo] {
        [
            info("/repo", .branch(.localBranch("main"), at: ObjectName("a")), isMain: true),
            info("/wt/task", .branch(.localBranch("task"), at: ObjectName("b"))),
            info("/wt/look", .detached(ObjectName("c"))),
            info("/wt/also", .detached(ObjectName("c"))),
            info("/wt/gone", .detached(ObjectName("d")), isPrunable: true),
        ]
    }

    /// Every listed branch maps to its worktree.
    func testBranchesMapToTheirWorktrees() {
        let map = snapshot(list)
        XCTAssertEqual(map.worktreesByBranch[.localBranch("task")]?.path, "/wt/task")
        XCTAssertEqual(map.worktreesByBranch[.localBranch("main")]?.path, "/repo")
        XCTAssertNil(map.worktreesByBranch[.localBranch("gone")])
    }

    /// Detached HEADs mark their commit, several worktrees on one commit included; a worktree whose folder is gone marks nothing.
    func testDetachedHeadsByCommit() {
        let map = snapshot(list)
        XCTAssertEqual(map.detachedWorktrees[ObjectName("c")]?.map(\.path), ["/wt/look", "/wt/also"])
        XCTAssertNil(map.detachedWorktrees[ObjectName("d")])
    }

    /// A folder reached through a symlink finds the worktree git lists under its real path.
    func testWorktreeFoundThroughASymlink() throws {
        let real = FileManager.default.temporaryDirectory.appendingPathComponent("wtmap-\(UUID().uuidString)")
        let link = real.deletingLastPathComponent().appendingPathComponent(real.lastPathComponent + "-link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: link); try? FileManager.default.removeItem(at: real) }
        let listed = [info(real.resolvingSymlinksInPath().path, .branch(.localBranch("main"), at: ObjectName("a")))]
        XCTAssertEqual(snapshot(listed).worktree(at: FilePath(link.path))?.worktree.path, FilePath(real.resolvingSymlinksInPath().path))
        XCTAssertNil(snapshot(listed).worktree(at: FilePath("/nonexistent")))
    }
}
