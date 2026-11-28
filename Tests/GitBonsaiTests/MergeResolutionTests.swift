import XCTest
import GitEngine
@testable import GitBonsai

/// Building a result change by change, without a repository.
final class MergeResolutionTests: XCTestCase {
    private let document = MergeDocument(regions: [
        .same(["a"]),
        .change(MergeChange(base: ["b"], ours: ["b ours"], theirs: ["b theirs"], kind: .conflict)),
        .same(["c"]),
        .change(MergeChange(base: ["d"], ours: ["d"], theirs: ["d theirs"], kind: .theirs)),
    ], encoding: .utf8, endsWithNewline: true)

    func testChangesOfOneSideStartTakenAndConflictsOpen() {
        let resolution = MergeResolution(document: document)
        XCTAssertEqual(resolution.openConflicts, 1)
        XCTAssertNil(resolution.result(at: 0))
        XCTAssertEqual(resolution.result(at: 1), ["d theirs"])
        XCTAssertNil(resolution.text)
    }

    func testTakingBothSidesKeepsTheOrderOfTheClicks() {
        var resolution = MergeResolution(document: document)
        resolution.take(.theirs, at: 0)
        resolution.take(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs", "b ours"])
        resolution.take(.theirs, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs", "b ours"], "taking a side twice does not repeat it")
        XCTAssertEqual(resolution.text, "a\nb theirs\nb ours\nc\nd theirs\n")
    }

    func testIgnoringEveryTakenSideKeepsTheBase() {
        var resolution = MergeResolution(document: document)
        resolution.ignore(.ours, at: 0)
        XCTAssertTrue(resolution.isResolved(0), "ignoring one side decides the conflict")
        XCTAssertEqual(resolution.result(at: 0), ["b"])
        resolution.ignore(.theirs, at: 1)
        XCTAssertEqual(resolution.result(at: 1), ["d"], "a change of one side can be undone")
    }

    func testWordMergeReplacesTheSidesUntilASideIsTakenAgain() {
        var resolution = MergeResolution(document: document)
        resolution.setMerged(["b both"], at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b both"])
        resolution.take(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b ours"])
    }

    func testWholeFileChoiceOnlyTouchesOpenConflicts() {
        var resolution = MergeResolution(document: document)
        resolution.ignore(.theirs, at: 1)
        resolution.takeInOpenConflicts([.ours, .theirs])
        XCTAssertEqual(resolution.result(at: 0), ["b ours", "b theirs"])
        XCTAssertEqual(resolution.result(at: 1), ["d"])
    }

    func testUntakingTheOnlySideOpensTheConflictAgain() {
        var resolution = MergeResolution(document: document)
        resolution.toggle(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b ours"])
        resolution.toggle(.ours, at: 0)
        XCTAssertFalse(resolution.isResolved(0), "nothing taken leaves the conflict open")
        XCTAssertEqual(resolution.segments[1].lines, ["b"], "the base stands in for the open conflict")
    }

    func testUntakingOneOfBothSidesKeepsTheOther() {
        var resolution = MergeResolution(document: document)
        resolution.take(.ours, at: 0)
        resolution.take(.theirs, at: 0)
        resolution.untake(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs"])
        resolution.take(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs", "b ours"], "taken again, a side goes below what is there")
    }

    func testNonConflictingChangesCanBeUntakenAndTakenAgainPerSide() {
        var resolution = MergeResolution(document: document)
        resolution.toggle(.theirs, at: 1)
        XCTAssertTrue(resolution.isResolved(1), "a change of one side stays decided with the base")
        XCTAssertEqual(resolution.result(at: 1), ["d"])
        XCTAssertEqual(resolution.untakenNonConflicting(.theirs), 1)
        resolution.takeNonConflicting([.ours])
        XCTAssertEqual(resolution.result(at: 1), ["d"], "ours did not change this place")
        resolution.takeNonConflicting([.theirs])
        XCTAssertEqual(resolution.result(at: 1), ["d theirs"])
        XCTAssertNil(resolution.result(at: 0), "conflicts are left to the user")
    }

    func testTypingIntoAChangeDecidesItAndATakeThereReplacesTheTypedLines() {
        var resolution = MergeResolution(document: document)
        resolution.edit(["a", "b mine", "c", "d theirs"])
        XCTAssertEqual(resolution.result(at: 0), ["b mine"])
        XCTAssertEqual(resolution.openConflicts, 0)
        resolution.toggle(.theirs, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs"], "a take rebuilds its change from the base and the takes")
    }

    func testTypedLinesElsewhereSurviveTakesAndUntakes() {
        var resolution = MergeResolution(document: document)
        resolution.edit(["a typed", "b", "c", "d theirs"])
        resolution.edit(["a typed", "b", "c", "d theirs", "e added"])
        XCTAssertEqual(resolution.sameEdits[0], ["a typed"])
        XCTAssertEqual(resolution.result(at: 1), ["d theirs", "e added"], "an insertion at the end belongs to the change before it")
        resolution.take(.ours, at: 0)
        resolution.untake(.ours, at: 0)
        resolution.take(.theirs, at: 0)
        XCTAssertEqual(resolution.text, "a typed\nb theirs\nc\nd theirs\ne added\n")
    }

    func testAnEditAcrossSegmentsGoesToTheFirst() {
        var resolution = MergeResolution(document: document)
        resolution.take(.ours, at: 0)
        resolution.edit(["a", "joined", "d theirs"])
        XCTAssertEqual(resolution.result(at: 0), ["joined"])
        XCTAssertEqual(resolution.sameEdits[2], [])
        XCTAssertEqual(resolution.text, "a\njoined\nd theirs\n")
    }

    func testStatesFromAnotherDocumentAreDropped() {
        var earlier = MergeResolution(document: document)
        earlier.take(.ours, at: 0)
        XCTAssertEqual(MergeResolution(document: document, states: earlier.states).result(at: 0), ["b ours"])
        XCTAssertNil(MergeResolution(document: document, states: [earlier.states[0]]).result(at: 0))
    }

    func testTakingBothSidesOfOneLineInEitherOrderAndAnUndo() {
        let document = MergeDocument(regions: [
            .same(["one"]),
            .change(MergeChange(base: ["two"], ours: ["TWO main"], theirs: ["TWO feature"], kind: .conflict)),
            .same(["three"]),
        ], encoding: .utf8, endsWithNewline: true)
        var oursFirst = MergeResolution(document: document)
        oursFirst.take(.ours, at: 0)
        oursFirst.take(.theirs, at: 0)
        XCTAssertEqual(oursFirst.text, "one\nTWO main\nTWO feature\nthree\n")
        var theirsFirst = MergeResolution(document: document)
        theirsFirst.take(.theirs, at: 0)
        theirsFirst.take(.ours, at: 0)
        XCTAssertEqual(theirsFirst.text, "one\nTWO feature\nTWO main\nthree\n")
        theirsFirst.toggle(.theirs, at: 0)
        XCTAssertEqual(theirsFirst.text, "one\nTWO main\nthree\n")
        theirsFirst.edit(["one", "TWO main", "three", "four"])
        theirsFirst.toggle(.theirs, at: 0)
        XCTAssertEqual(theirsFirst.text, "one\nTWO main\nTWO feature\nthree\nfour\n", "typed lines outside the change stay")
    }
}
