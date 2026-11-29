import GitEngine
import XCTest
@testable import GitBonsai

/// What a local tag's menu offers per remote, from what each remote has.
final class TagRowsTests: XCTestCase {
    private let there = RemoteTag(object: "b2", commit: "b2")

    func testEachRemoteGetsOnlyThePushAndDeleteThatApply() {
        let tag = Tag(ref: .tag("v1"), object: "a1", commit: "a1", isAnnotated: false, date: Date(), subject: "")
        let rows = TagRows(tags: [tag], remotes: ["lacking", "same", "other", "silent"], states: [
            ("lacking", [.tag("v1"): .localOnly]),
            ("same", [.tag("v1"): .same]),
            ("other", [.tag("v1"): .differs(local: tag, remote: there)]),
        ])

        let offers = rows.remoteOffers(.tag("v1"), remotes: ["lacking", "same", "other", "silent"])

        XCTAssertEqual(offers.map(\.remote), ["lacking", "same", "other", "silent"])
        XCTAssertEqual(offers.map(\.push), [.add, nil, .replace, .add], "push where the tag is missing, replace where it differs; a remote that has not answered is offered the push")
        XCTAssertEqual(offers.map(\.canDelete), [false, true, true, true], "delete only where the remote may have it")
    }

    /// Deleting offers every remote that may have the tag, checked only where it is known to.
    func testDeletionOffersRemotesThatMayHaveTheTagCheckedWhereKnown() {
        let tag = Tag(ref: .tag("v1"), object: "a1", commit: "a1", isAnnotated: false, date: Date(), subject: "")
        let rows = TagRows(tags: [tag], remotes: ["lacking", "same", "other", "silent"], states: [
            ("lacking", [.tag("v1"): .localOnly]),
            ("same", [.tag("v1"): .same]),
            ("other", [.tag("v1"): .differs(local: tag, remote: there)]),
        ])

        let deletions = rows.remoteDeletions(.tag("v1"), remotes: ["lacking", "same", "other", "silent"])

        XCTAssertEqual(deletions.map(\.remote), ["same", "other", "silent"])
        XCTAssertEqual(deletions.map(\.isChecked), [true, true, false])
    }

    func testDeletionOffersNoRemoteWhereNoneHasTheTag() {
        let tag = Tag(ref: .tag("v1"), object: "a1", commit: "a1", isAnnotated: false, date: Date(), subject: "")
        let rows = TagRows(tags: [tag], remotes: ["origin"], states: [("origin", [.tag("v1"): .localOnly])])
        XCTAssertTrue(rows.remoteDeletions(.tag("v1"), remotes: ["origin"]).isEmpty)
    }
}
