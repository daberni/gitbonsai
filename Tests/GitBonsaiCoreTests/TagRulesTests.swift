import GitEngine
import XCTest
@testable import GitBonsaiCore

/// What a tag's menu offers per remote, from how the tag stands on each.
final class TagRulesTests: XCTestCase {
    private let tag = Tag(ref: .tag("v1"), object: "a1", commit: "a1", isAnnotated: false, date: Date(), subject: "")
    private let there = RemoteTag(object: "b2", commit: "b2")

    /// "silent" has not answered.
    private var states: TagRules.States {
        [("lacking", .localOnly), ("same", .same), ("other", .differs(local: tag, remote: there)), ("silent", nil)]
    }

    func testPushIsOfferedWhereTheRemoteLacksTheTagHasAnotherOrDidNotAnswer() {
        XCTAssertEqual(TagRules.remotesForPush(states), ["lacking", "other", "silent"])
    }

    /// Deleting offers every remote that may have the tag, checked only where it is known to.
    func testDeletionOffersRemotesThatMayHaveTheTagCheckedWhereKnown() {
        let deletions = TagRules.remoteDeletions(states)

        XCTAssertEqual(deletions.map(\.remote), ["same", "other", "silent"])
        XCTAssertEqual(deletions.map(\.isChecked), [true, true, false])
    }

    func testDeletionOffersNoRemoteWhereNoneHasTheTag() {
        XCTAssertTrue(TagRules.remoteDeletions([("origin", .localOnly)]).isEmpty)
    }

    func testFetchIsOfferedFromTheRemotesThatAloneHaveTheTag() {
        XCTAssertEqual(TagRules.remotesOnlyHaving([("origin", .remoteOnly(there)), ("mirror", nil)]), ["origin"])
    }
}
