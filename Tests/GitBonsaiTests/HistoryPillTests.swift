import AppKit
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

    private func glyphs(_ branch: String, checkedOut: String?, current: Worktree?, elsewhere: [Ref: Worktree] = [:], detached: Bool = false) -> [NSImage] {
        let listing = RefListing(branches: [Branch(ref: .localBranch(branch), commit: ObjectName("sha-" + branch))])
        let listed = ([current].compactMap { $0 } + elsewhere.values).map { WorktreeInfo(worktree: $0, status: nil) }
        let snapshot = RepositorySnapshot(refs: listing, stashes: [], worktrees: listed)
        let pills = PillModel.pills(for: [.localBranch(branch)], in: snapshot, checkedOut: checkedOut.map { .localBranch($0) }, current: current, at: ObjectName("sha-" + branch), detachedHead: detached)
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

/// A branch and its remote branches at one commit share one pill named without the remote; the owners of the remotes follow at its end, in the order of the refs.
@MainActor
final class RemoteOwnerPillTests: XCTestCase {
    private let origin = Remote("origin", url: "git@github.com:octo-cat/bonsai.git")
    private let upstream = Remote("upstream", url: "https://github.com/bonsai-org/bonsai")
    private let mirror = Remote("mirror", url: "/srv/git/bonsai.git")

    func testLocalAndRemoteBranchesShareOnePillWithTheRemotesAtItsEnd() {
        let commit = ObjectName("sha-main")
        let refs: [Ref] = [.localBranch("main"), .remoteBranch("main", on: origin), .remoteBranch("main", on: upstream), .remoteBranch("feature", on: upstream)]
        let listing = RefListing(branches: [Branch(ref: .localBranch("main"), commit: commit)], remoteTrackingBranches: [origin, upstream].map { RemoteTrackingBranch(ref: .remoteBranch("main", on: $0), commit: commit, remote: Remote($0.name)) } + [RemoteTrackingBranch(ref: .remoteBranch("feature", on: upstream), commit: commit, remote: Remote(upstream.name))])
        let pills = PillModel.pills(for: refs, in: RepositorySnapshot(refs: listing, stashes: [], worktrees: []), checkedOut: nil, current: nil, at: commit, detachedHead: false, remoteAvatar: { OwnerAvatar(name: $0.name, fallback: .initials) })
        XCTAssertEqual(pills.map(\.name), ["main", "feature"])
        XCTAssertEqual(pills[0].glyphs, [.laptop])
        XCTAssertEqual(pills[0].remotes.map(\.name), ["origin", "upstream"])
        XCTAssertEqual(pills[1].glyphs, [])
        XCTAssertEqual(pills[1].remotes.map(\.name), ["upstream"])
    }

    /// Remote-tracking branches know only the remote's name; its URL, and with it the owner, comes from the configured remotes.
    func testOwnerComesFromTheConfiguredRemoteURL() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AvatarStore(cacheDirectory: directory, fetcher: NoAvatars()) { .initialsOnly }
        let configured = [origin, upstream, mirror]
        XCTAssertEqual(store.ownerAvatar(of: Remote("origin"), among: configured).name, "octo-cat")
        XCTAssertEqual(store.ownerAvatar(of: Remote("upstream"), among: configured).name, "bonsai-org")
        XCTAssertEqual(store.ownerAvatar(of: Remote("mirror"), among: configured).name, "mirror")
        XCTAssertNil(store.ownerAvatar(of: Remote("origin"), among: configured).image)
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
