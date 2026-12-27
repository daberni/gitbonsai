import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Which refs the ref picker and the tag menu let the user check out.
@MainActor
final class GoToRefCheckoutTests: XCTestCase {
    private var tracking: TrackingFixture!
    private var fixture: FixtureRepo { tracking.repo }

    override func setUp() async throws {
        tracking = try TrackingFixture()
    }

    override func tearDown() async throws {
        tracking?.remove()
    }

    func testGoToRefDisablesCheckoutForUpToDateRemoteAndForTags() async throws {
        try fixture.git("switch", "-q", "main")
        try fixture.git("tag", "v1")
        let tab = TabFixture(fixture)
        defer { tab.context.lifecycle.close() }
        try await tab.load()

        func checkoutReason(_ name: String) throws -> String? {
            let command = try XCTUnwrap(tab.controller.allCommands().first { $0.id == CommandSpec.goToRef.id })
            guard case .choose(_, let choices) = command.action else { XCTFail("Missing ref picker"); return nil }
            let entry = try XCTUnwrap(choices().compactMap(\.refEntry).first { $0.target.name == name })
            return entry.checkoutBlocked
        }

        XCTAssertEqual(try checkoutReason("origin/main"), CommandRules.Blocker.checkedOut.reason.text)
        XCTAssertEqual(try checkoutReason("v1"), CommandRules.Blocker.notCheckoutable.reason.text, "a tag is only gone to")
        XCTAssertNil(try checkoutReason("work"))
        XCTAssertEqual(try checkoutReason("main"), CommandRules.Blocker.checkedOut.reason.text)
        let rebase = OperationProgress(kind: .rebase, step: nil, total: nil, branch: nil, onto: nil, commit: nil)
        tab.model.loader.apply(tab.model.state.snapshot, status: tab.model.state.status, operationProgress: rebase)
        XCTAssertEqual(try checkoutReason("work"), CommandRules.Blocker.operationInProgress(.rebase).reason.text)
        try fixture.git("switch", "-q", "--detach", "v1")
        await tab.model.loader.refresh()
        XCTAssertEqual(tab.controller.tagMenu(.tag("v1")).entry("Checkout (Detached HEAD)")?.disabledReason, CommandRules.Blocker.checkedOut.reason.text)
    }
}
