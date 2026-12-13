import Foundation
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

final class OutlineStateStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    // Its own domain per run: parallel test processes would otherwise clear each other's defaults.
    private let suite = "OutlineStateStoreTests.\(UUID().uuidString)"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testStateSurvivesANewStore() {
        let state = OutlineState(collapsed: ["remote:origin", "local/bugfix/"], known: ["local", "remote:origin"])
        OutlineStateStore(defaults: defaults, key: "outline").save(state, for: "/repo", keepingOnly: ["/repo"])
        XCTAssertEqual(OutlineStateStore(defaults: defaults, key: "outline").state(for: "/repo"), state)
        XCTAssertNil(OutlineStateStore(defaults: defaults, key: "outline").state(for: "/other"))
    }

    func testSavingPrunesRepositoriesNoLongerKnown() {
        let store = OutlineStateStore(defaults: defaults, key: "outline")
        store.save(OutlineState(collapsed: ["a"]), for: "/gone", keepingOnly: [])
        store.save(OutlineState(collapsed: ["b"]), for: "/kept", keepingOnly: ["/gone"])
        store.save(OutlineState(collapsed: ["c"]), for: "/current", keepingOnly: ["/kept"])
        XCTAssertNil(store.state(for: "/gone"))
        XCTAssertEqual(store.state(for: "/kept")?.collapsed, ["b"])
        XCTAssertEqual(store.state(for: "/current")?.collapsed, ["c"], "the saved repository stays even when it is not in the known list")
    }
}
