import AppKit
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The commit a typed SHA or revision names is looked up while the picker stays usable.
@MainActor
final class RefPickerLookupTests: XCTestCase {
    /// The lookup of a text typed before the picker closed answers after it opened again: the current choice stays selected.
    func testLateLookupLeavesTheReopenedPickerAlone() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let head = try repo.commit("first")
        try repo.git("branch", "topic")
        let repository = Repository(commonDirectory: FilePath(repo.url.appendingPathComponent(".git").path))
        let worktree = Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: repository)
        let catalog = RefCatalog(refs: try await repository.refListing(), current: [])
        let picker = RefPicker(worktree: worktree)
        picker.setCatalog(catalog, selection: try XCTUnwrap(catalog.item(titled: "topic")))
        let window = Snapshot.window(for: picker.button, size: CGSize(width: 300, height: 40), appearance: .aqua)
        defer { window.close() }
        // A popover opens only from a window that is ordered in.
        window.orderFront(nil)
        let slow = try SlowRef(at: repo.url.appendingPathComponent(".git/refs/heads/slow"))

        picker.button.onOpen?()
        let (table, search) = try controls()
        let chosen = table.selectedRow
        XCTAssertGreaterThan(chosen, 1, "the current choice is not the first item")
        SheetUI.enter("slow", in: search)
        XCTAssertEqual(table.numberOfRows, 0)
        picker.close()
        try await waitUntil { !picker.button.isOpen }
        picker.button.onOpen?()
        XCTAssertEqual(table.selectedRow, chosen)
        try slow.answer(with: head)
        // Longer than git takes for the rest of the lookup.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(table.selectedRow, chosen)
        picker.close()
    }

    private func controls() throws -> (NSTableView, NSTextField) {
        let views = NSApp.windows.compactMap(\.contentView).flatMap(SheetUI.descendants(of:))
        let table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.last { $0.accessibilityIdentifier() == "refPicker.results" })
        let panel = try XCTUnwrap(table.enclosingScrollView?.superview)
        return (table, try XCTUnwrap(SheetUI.descendants(of: panel).compactMap { $0 as? PlainTextField }.first))
    }
}

/// A branch whose file is a pipe: git waits for its commit until the test gives it, as a lookup in a large or busy repository takes its time.
private struct SlowRef {
    private let url: URL
    private let pipe: FileHandle

    init(at url: URL) throws {
        self.url = url
        guard mkfifo(url.path, 0o644) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // Open for both, so neither side waits for the other to open it.
        pipe = try XCTUnwrap(FileHandle(forUpdatingAtPath: url.path))
    }

    func answer(with commit: ObjectName) throws {
        let line = Data("\(commit.rawValue)\n".utf8)
        // A file takes the pipe's place first, for a git that opens the branch only now.
        let file = url.deletingLastPathComponent().appendingPathComponent("slow.new")
        try line.write(to: file)
        guard rename(file.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try pipe.write(contentsOf: line)
        try pipe.close()
    }
}
