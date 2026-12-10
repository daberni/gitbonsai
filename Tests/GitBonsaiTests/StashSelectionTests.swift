import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// Popping or applying a stash brings its changes back into the working directory, so the history selects that row.
@MainActor
final class StashSelectionTests: XCTestCase {
    func testPopAndApplySelectTheWorkingDirectory() async throws {
        let repo = try FixtureRepo(name: "stash-selection")
        defer { repo.remove() }
        for index in 0..<5 { try repo.commit("Commit \(index)", contents: "\(index)\n") }
        try repo.write("Notes.txt", "kept aside\n")
        _ = try repo.git(["stash", "push", "-u", "-q", "-m", "Aside"])

        let fixture = TabFixture(repo)
        let controller = fixture.controller
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 500), appearance: .aqua)
        defer { window.close() }
        fixture.model.loader.load()
        try await waitUntil { !fixture.model.loader.isLoading && fixture.model.state.history.commitCount > 0 }

        for title in ["Apply Stash", "Pop Stash"] {
            // The applied changes go away again so the pop does not collide with them.
            if title == "Pop Stash" { _ = try repo.git(["clean", "-fdq"]) }
            controller.history.navigate(to: try repo.objectName("HEAD~3"))
            let stash = try XCTUnwrap(fixture.model.state.snapshot.stashes.first)
            let menu = fixture.controller.stashMenu(stash.commitID)
            try XCTUnwrap(menu.entry(title)).run()
            try await waitUntil { controller.history.selectedID == HistoryRows.wipID }
            XCTAssertEqual(controller.history.selectedID, HistoryRows.wipID, title)
        }
        XCTAssertTrue(fixture.model.state.snapshot.stashes.isEmpty, "the pop removed the stash")
    }
}
