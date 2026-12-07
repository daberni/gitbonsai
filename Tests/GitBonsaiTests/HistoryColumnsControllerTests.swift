import AppKit
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The history runs underneath the glass panels; whatever changes its columns, they keep clear of the panels.
@MainActor
final class HistoryColumnsControllerTests: XCTestCase {
    func testResetColumnsKeepsThePanelInsets() throws {
        let suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        let persistence = Persistence(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let header = HistoryHeaderView()
        let controller = HistoryColumnsController(header: header, table: HistoryTableView(), guide: ColumnGuideView(), store: ColumnStore(persistence: persistence), settings: AppSettings(persistence: persistence))
        let leading = Theme.Sidebar.defaultWidth
        let trailing = Theme.Detail.defaultWidth
        controller.setInsets(leading: leading, trailing: trailing)
        let menu = try XCTUnwrap(header.makeMenu?())
        let reset = try XCTUnwrap(menu.items.first { $0.action == NSSelectorFromString("resetColumns:") })

        let target = try XCTUnwrap(reset.target as? NSObject)
        target.perform(reset.action, with: reset)

        XCTAssertEqual(controller.columns.leadingInset, leading)
        XCTAssertEqual(controller.columns.trailingInset, trailing)
    }
}
