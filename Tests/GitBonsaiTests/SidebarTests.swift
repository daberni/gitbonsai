import GitBonsaiTestSupport
import AppKit
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The sidebar's tree from refs and worktrees, which sections start collapsed, and how the outline keeps and restores what the user opened.
@MainActor
final class SidebarTests: XCTestCase {
    private func ref(_ fullName: String) -> Ref { Ref(fullName)! }

    /// The refs as one listing, all at the same commit.
    private func listing(_ refs: [Ref]) -> RefListing {
        RefListing(
            branches: refs.filter { $0.kind == .branch }.map { Branch(ref: $0, commit: "c0ffee") },
            remoteTrackingBranches: refs.filter { $0.kind == .remoteTrackingBranch }.map { RemoteTrackingBranch(ref: $0, commit: "c0ffee", remote: Remote(String($0.shortName.prefix { $0 != "/" }))) },
            tags: refs.filter { $0.kind == .tag }.map { Tag(ref: $0, object: "c0ffee", commit: "c0ffee", isAnnotated: false, date: Date(), subject: "") }
        )
    }

    private func ids(_ nodes: [SidebarNode]) -> [String] { nodes.map(\.id) }

    func testTreeGroupsBranchesIntoFoldersAndOrdersRemotesWithOriginFirst() {
        let refs = [
            ref("refs/heads/main"),
            ref("refs/heads/feature/b"), ref("refs/heads/feature/a"), ref("refs/heads/fix"),
            ref("refs/tags/v1"), ref("refs/tags/v2"),
            ref("refs/remotes/upstream/main"),
            ref("refs/remotes/origin/main"),
        ]
        var outline = SidebarOutline()
        let roots = outline.nodes(from: SidebarContent(refs: listing(refs), checkedOut: "refs/heads/main", remotes: ["origin", "upstream", "empty"]))

        XCTAssertEqual(ids(roots), ["section:worktrees", "panel:tags", "section:local", "section:remote:origin", "section:remote:empty", "section:remote:upstream", "addRemote"], "a configured remote without branches still gets its header")
        guard case .row(let tags) = roots[1].item else { return XCTFail("tags row") }
        XCTAssertEqual(tags.value, "2")
        let local = roots[2]
        XCTAssertEqual(ids(local.children), ["workingDirectory", "panel:stashes", "folder:local/feature/", "ref:refs/heads/fix", "ref:refs/heads/main"], "folders sort among branches by name")
        XCTAssertEqual(ids(local.children[2].children), ["ref:refs/heads/feature/a", "ref:refs/heads/feature/b"])
        XCTAssertEqual(local.children[2].expansionKey, "local/feature/")
        XCTAssertEqual(ids(roots[3].children), ["ref:refs/remotes/origin/main"], "the remote's HEAD is left out")
        guard case .row(let main) = local.children[4].item else { return XCTFail("main row") }
        XCTAssertTrue(main.isCheckedOut)
        XCTAssertNil(main.checkout, "the checked-out branch has nothing to check out")
    }

    func testOnlyTheFirstSmallRemoteStartsOpenAndALaterChoiceIsKept() {
        let many = (0...40).map { ref("refs/remotes/big/b\($0)") }
        var outline = SidebarOutline()
        _ = outline.nodes(from: SidebarContent(refs: listing([ref("refs/remotes/origin/main")] + many), remotes: ["origin", "big"]))
        XCTAssertFalse(outline.isCollapsed("remote:origin"))
        XCTAssertTrue(outline.isCollapsed("remote:big"), "later remotes start collapsed")

        var small = SidebarOutline()
        _ = small.nodes(from: SidebarContent(refs: listing(many.map { ref($0.rawValue.replacingOccurrences(of: "/big/", with: "/origin/")) }), remotes: ["origin"]))
        XCTAssertTrue(small.isCollapsed("remote:origin"), "even origin starts collapsed with more branches than the limit")

        outline.setCollapsed("remote:big", false)
        _ = outline.nodes(from: SidebarContent(refs: listing(many), remotes: ["big"]))
        XCTAssertFalse(outline.isCollapsed("remote:big"), "a section seen before keeps the user's choice")
    }

    func testExpandToShowOpensSectionAndFolderAndNamesTheNodeOfTheTree() {
        let refs = [ref("refs/heads/feature/a"), ref("refs/remotes/origin/fix/b")]
        var outline = SidebarOutline(state: OutlineState(collapsed: ["local", "local/feature/", "remote:origin", "remote:origin/fix/"]))
        let local = outline.expand(toShow: RefJump.Target(kind: .localBranch(isHead: false), ref: .localBranch("feature/a"), name: "feature/a", commit: nil))
        let remote = outline.expand(toShow: RefJump.Target(kind: .remoteBranch(remote: "origin"), ref: .remoteBranch("fix/b", on: "origin"), name: "origin/fix/b", commit: nil))
        XCTAssertTrue(outline.state.collapsed.isEmpty)
        let all = outline.nodes(from: SidebarContent(refs: listing(refs), remotes: ["origin"])).flatMap { [$0] + $0.children + $0.children.flatMap(\.children) }
        XCTAssertNotNil(all.first { $0.id == local }, "the id it returns is the node's")
        XCTAssertNotNil(all.first { $0.id == remote })
    }

    /// A loaded sidebar in a window, on a repository with a folder of branches.
    private func sidebar() async throws -> (TabFixture, SidebarView, NSWindow) {
        let repo = try FixtureRepo()
        _ = try repo.commit("Root")
        _ = try repo.git("branch", "feature/one")
        _ = try repo.git("branch", "feature/two")
        let fixture = TabFixture(repo)
        fixture.model.loader.load()
        try await waitUntil { fixture.model.state.hasSnapshot && !fixture.model.loader.isLoading }
        let sidebar = SidebarView(sessions: fixture.context.app.sessions)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        sidebar.frame = window.contentView!.bounds
        window.contentView!.addSubview(sidebar)
        sidebar.reload(from: SidebarModel(state: fixture.model.state, avatars: fixture.context.app.avatars))
        return (fixture, sidebar, window)
    }

    /// A borderless button without title or image reports no content to `NSButtonCell.hitTest`, so a mouse click never started tracking.
    func testHeaderPlusTakesAMouseClick() async throws {
        let (_, sidebar, window) = try await sidebar()
        defer { window.close() }
        let row = try XCTUnwrap((0..<sidebar.outlineView.numberOfRows).first { if case .header("local", _, _, _, _, _) = sidebar.node(atRow: $0)?.item { true } else { false } })
        let cell = try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        cell.layoutSubtreeIfNeeded()
        let button = try SheetUI.first(LinkButton.self, in: cell)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertFalse(button.isHidden)
        XCTAssertNotEqual(button.cell?.hitTest(for: click, in: button.bounds, of: button), [])
    }

    private func toggle(in sidebar: SidebarView, _ node: SidebarNode) {
        let outline = sidebar.outlineView
        if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
    }

    func testCollapsingAFolderIsStoredAndRestoredByANewSidebar() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        let folder = try XCTUnwrap(sidebar.row(of: "folder:local/feature/"))
        XCTAssertNotNil(sidebar.row(of: "ref:refs/heads/feature/one"), "folders start open")

        toggle(in: sidebar, try XCTUnwrap(sidebar.node(atRow: folder)))
        XCTAssertNil(sidebar.row(of: "ref:refs/heads/feature/one"))
        XCTAssertEqual(fixture.context.app.sessions.sidebarState(for: fixture.model.state.worktree.path)?.collapsed.contains("local/feature/"), true)

        sidebar.reload(from: SidebarModel(state: fixture.model.state, avatars: fixture.context.app.avatars))
        XCTAssertNil(sidebar.row(of: "ref:refs/heads/feature/one"), "a reload keeps it collapsed")

        let restored = SidebarView(sessions: fixture.context.app.sessions)
        restored.reload(from: SidebarModel(state: fixture.model.state, avatars: fixture.context.app.avatars))
        XCTAssertNotNil(restored.row(of: "folder:local/feature/"))
        XCTAssertNil(restored.row(of: "ref:refs/heads/feature/one"), "a new sidebar restores the stored state")
    }

    func testCollapsedSectionKeepsItsFoldersStateWhenOpenedAgain() async throws {
        let (_, sidebar, window) = try await sidebar()
        defer { window.close() }
        toggle(in: sidebar, try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "folder:local/feature/")))))
        let local = try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "section:local"))))
        toggle(in: sidebar, local)
        XCTAssertNil(sidebar.row(of: "folder:local/feature/"))
        toggle(in: sidebar, local)
        toggle(in: sidebar, try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "folder:local/feature/")))))
        XCTAssertNotNil(sidebar.row(of: "ref:refs/heads/feature/one"))
        toggle(in: sidebar, local)
        toggle(in: sidebar, local)
        XCTAssertNotNil(sidebar.row(of: "ref:refs/heads/feature/one"), "collapsing the section does not collapse the open folder in it")
        toggle(in: sidebar, try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "folder:local/feature/")))))
        toggle(in: sidebar, local)
        XCTAssertNil(sidebar.row(of: "folder:local/feature/"))
        toggle(in: sidebar, local)
        XCTAssertNotNil(sidebar.row(of: "folder:local/feature/"))
        XCTAssertNil(sidebar.row(of: "ref:refs/heads/feature/one"), "the folder stays as it was")
    }

    func testRevealOpensTheFolderAndSelectsTheBranch() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        toggle(in: sidebar, try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "section:local")))))
        XCTAssertNil(sidebar.row(of: "ref:refs/heads/feature/two"))
        XCTAssertEqual(fixture.context.app.sessions.sidebarState(for: fixture.model.state.worktree.path)?.collapsed, ["local"])

        sidebar.reveal(RefJump.Target(kind: .localBranch(isHead: false), ref: .localBranch("feature/two"), name: "feature/two", commit: nil))

        let row = try XCTUnwrap(sidebar.row(of: "ref:refs/heads/feature/two"))
        XCTAssertEqual(sidebar.outlineView.selectedRow, row)
        XCTAssertNotNil(fixture.model, "the sidebar holds the model weakly")
    }

    private func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    func testSpaceShowsTheBranchAndReturnChecksItOut() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        var shown: [ObjectName] = []
        var checkedOut: [CheckoutTarget] = []
        sidebar.onSelectCommit = { shown.append($0) }
        sidebar.onCheckout = { target in checkedOut.append(target) }
        let row = try XCTUnwrap(sidebar.row(of: "ref:refs/heads/feature/one"))
        sidebar.outlineView.selectRowIndexes([row], byExtendingSelection: false)
        shown = []

        sidebar.outlineView.keyDown(with: key(KeyCode.space, " ", in: window))
        sidebar.outlineView.keyDown(with: key(KeyCode.return, "\r", in: window))

        XCTAssertEqual(shown, [try XCTUnwrap(fixture.model.state.headSHA)])
        XCTAssertEqual(checkedOut, [.localBranch(.localBranch("feature/one"))])
    }

    func testReturnOnAFolderFoldsItAndSpaceOnTheCheckedOutBranchChecksNothingOut() async throws {
        let (_, sidebar, window) = try await sidebar()
        defer { window.close() }
        var checkedOut = 0
        sidebar.onCheckout = { _ in checkedOut += 1 }
        sidebar.outlineView.selectRowIndexes([try XCTUnwrap(sidebar.row(of: "folder:local/feature/"))], byExtendingSelection: false)
        sidebar.outlineView.keyDown(with: key(KeyCode.return, "\r", in: window))
        XCTAssertNil(sidebar.row(of: "ref:refs/heads/feature/one"), "⏎ does what a click does where there is nothing to go to")

        sidebar.outlineView.selectRowIndexes([try XCTUnwrap(sidebar.row(of: "ref:refs/heads/main"))], byExtendingSelection: false)
        sidebar.outlineView.keyDown(with: key(KeyCode.return, "\r", in: window))
        XCTAssertEqual(checkedOut, 0)
    }

    func testRowsTellVoiceOverWhatTheyShow() async throws {
        let (_, sidebar, window) = try await sidebar()
        defer { window.close() }
        sidebar.layoutSubtreeIfNeeded()
        func label(_ id: String) throws -> String? {
            let row = try XCTUnwrap(sidebar.row(of: id))
            return sidebar.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true)?.accessibilityLabel()
        }
        XCTAssertEqual(try label("ref:refs/heads/main"), "main, checked out")
        XCTAssertEqual(try label("section:local"), "Local, 3")
        XCTAssertEqual(try label("folder:local/feature/"), "feature/", "an open folder does not read its count")
        let folder = try XCTUnwrap(sidebar.node(atRow: XCTUnwrap(sidebar.row(of: "folder:local/feature/"))))
        toggle(in: sidebar, folder)
        XCTAssertEqual(try label("folder:local/feature/"), "feature/, 2")
        XCTAssertEqual(sidebar.outlineView.accessibilityLabel(), "Sidebar")
    }

    /// The outline can deliver an arrow key's selection change after the key event is over; it still shows the branch.
    func testASelectionChangeOutsideAKeyEventShowsTheBranch() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        var shown: [ObjectName] = []
        sidebar.onSelectCommit = { shown.append($0) }
        sidebar.outlineView.selectRowIndexes([try XCTUnwrap(sidebar.row(of: "ref:refs/heads/feature/two"))], byExtendingSelection: false)
        XCTAssertEqual(shown, [try XCTUnwrap(fixture.model.state.headSHA)])
    }

    /// A refresh restores the selected branch without moving the history, which may show another commit meanwhile.
    func testAReloadKeepsTheSelectionWithoutShowingItAgain() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        sidebar.outlineView.selectRowIndexes([try XCTUnwrap(sidebar.row(of: "ref:refs/heads/feature/two"))], byExtendingSelection: false)
        var shown: [ObjectName] = []
        sidebar.onSelectCommit = { shown.append($0) }
        sidebar.reload(from: SidebarModel(state: fixture.model.state, avatars: fixture.context.app.avatars))
        XCTAssertEqual(sidebar.outlineView.selectedRow, try XCTUnwrap(sidebar.row(of: "ref:refs/heads/feature/two")))
        XCTAssertEqual(shown, [])
    }

    /// Refreshes and pull requests reload the sidebar often; the rows the user scrolled to stay where they were.
    func testAReloadKeepsTheScrollPositionAndOpenFolders() async throws {
        let (fixture, sidebar, window) = try await sidebar()
        defer { window.close() }
        window.setContentSize(NSSize(width: 260, height: 90))
        sidebar.frame = window.contentView!.bounds
        sidebar.layoutSubtreeIfNeeded()
        let clip = try XCTUnwrap(sidebar.outlineView.enclosingScrollView?.contentView)
        let bottom = sidebar.outlineView.frame.height - clip.bounds.height
        XCTAssertGreaterThan(bottom, 0, "the rows must not fit")
        clip.scroll(to: NSPoint(x: 0, y: bottom))
        let folder = try XCTUnwrap(sidebar.outlineView.item(atRow: try XCTUnwrap(sidebar.row(of: "folder:local/feature/"))) as? SidebarNode)

        sidebar.reload(from: SidebarModel(state: fixture.model.state, avatars: fixture.context.app.avatars))

        XCTAssertEqual(clip.bounds.minY, bottom)
        XCTAssertTrue(sidebar.outlineView.item(atRow: try XCTUnwrap(sidebar.row(of: "folder:local/feature/"))) as? SidebarNode === folder, "the folder keeps its node, so the outline keeps it open")
    }
}
