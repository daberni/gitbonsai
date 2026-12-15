import XCTest
import System
@testable import GitEngine

/// Which file bursts count as the app's own writes.
final class WriteActivityTests: XCTestCase {
    private let path = FilePath("/write-activity-\(UUID().uuidString)")

    /// A status rewrote the index, and the file list's diff started before the burst ended: the later read must not cut off the earlier one's event.
    func testAReadThatStartsWhileAnotherSettlesKeepsItsEvents() async throws {
        WriteActivity.began(path, .indexRefresh)
        let event = Date()
        WriteActivity.ended(path, .indexRefresh)
        try await Task.sleep(for: .milliseconds(100))
        WriteActivity.began(path, .indexRefresh)
        WriteActivity.ended(path, .indexRefresh)
        XCTAssertTrue(WriteActivity.covers(path, from: event, to: Date(), indexOnly: true))
    }

    /// An outside change after the settle time stays someone else's, also when the app writes again before the burst ends.
    func testAChangeAfterTheSettleTimeIsSomeoneElses() async throws {
        WriteActivity.began(path, .indexRefresh)
        WriteActivity.ended(path, .indexRefresh)
        try await Task.sleep(for: .seconds(WriteActivity.settle + 0.1))
        let event = Date()
        WriteActivity.began(path, .indexRefresh)
        WriteActivity.ended(path, .indexRefresh)
        XCTAssertFalse(WriteActivity.covers(path, from: event, to: Date(), indexOnly: true))
    }

    /// An index-refreshing read rewrites only the index; any other file changed meanwhile is someone else's.
    func testAnIndexRefreshCoversOnlyTheIndex() {
        WriteActivity.began(path, .indexRefresh)
        let event = Date()
        XCTAssertTrue(WriteActivity.covers(path, from: event, to: event, indexOnly: true))
        XCTAssertFalse(WriteActivity.covers(path, from: event, to: event))
        WriteActivity.ended(path, .indexRefresh)
    }
}
