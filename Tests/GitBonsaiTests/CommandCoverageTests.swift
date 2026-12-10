import GitBonsaiTestSupport
import AppKit
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The menu bar and the tab's command providers agree: every repository command the menu bar places is built by some provider of a loaded tab.
/// Commands missing from the tab's assembled list would leave their menu items disabled.
@MainActor
final class CommandCoverageTests: XCTestCase {
    func testEveryRepositoryCommandOfTheMenuBarHasAProvider() async throws {
        let fixture = try RepositoryFixture()
        defer { fixture.remove() }
        let tab = TabFixture(fixture.repo)
        let controller = tab.controller
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 600), appearance: .aqua)
        defer {
            window.close()
            tab.context.lifecycle.close()
        }
        try await tab.load()

        let offered = Set(controller.allCommands().map(\.id))
        let placed = MainMenu.sections.flatMap(\.entries).compactMap { entry -> CommandSpec? in
            guard case .command(let spec) = entry, spec.scope == .repository else { return nil }
            return spec
        }
        XCTAssertFalse(placed.isEmpty)
        let missing = placed.filter { !offered.contains($0.id) }.map(\.id)
        XCTAssertEqual(missing, [], "menu bar commands no provider builds")
    }
}
