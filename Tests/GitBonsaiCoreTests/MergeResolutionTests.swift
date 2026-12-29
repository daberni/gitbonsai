import XCTest
import GitEngine
@testable import GitBonsaiCore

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

    func testWordMergeReplacesTheSidesUntilASideIsTakenAgain() {
        var resolution = MergeResolution(document: document)
        resolution.setMerged(["b both"], at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b both"])
        resolution.take(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b ours"])
    }

    func testWholeFileChoiceOnlyTouchesOpenConflicts() {
        var resolution = MergeResolution(document: document)
        resolution.untake(.theirs, at: 1)
        resolution.takeInOpenConflicts([.ours, .theirs])
        XCTAssertEqual(resolution.result(at: 0), ["b ours", "b theirs"])
        XCTAssertEqual(resolution.result(at: 1), ["d"])
    }

    func testUntakingTheOnlySideOpensTheConflictAgain() {
        var resolution = MergeResolution(document: document)
        resolution.take(.ours, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b ours"])
        resolution.untake(.ours, at: 0)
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
        resolution.untake(.theirs, at: 1)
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
        resolution.edit(1..<2, with: ["b mine"])
        XCTAssertEqual(resolution.result(at: 0), ["b mine"])
        XCTAssertEqual(resolution.openConflicts, 0)
        resolution.take(.theirs, at: 0)
        XCTAssertEqual(resolution.result(at: 0), ["b theirs"], "a take rebuilds its change from the base and the takes")
    }

    func testTypedLinesElsewhereSurviveTakesAndUntakes() {
        var resolution = MergeResolution(document: document)
        resolution.edit(0..<1, with: ["a typed"])
        resolution.edit(4..<4, with: ["e added"])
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
        resolution.edit(1..<3, with: ["joined"])
        XCTAssertEqual(resolution.result(at: 0), ["joined"])
        XCTAssertEqual(resolution.sameEdits[2], [])
        XCTAssertEqual(resolution.text, "a\njoined\nd theirs\n")
    }

    /// Undoing takes the lines back out in one go; the conflict must not end up decided with its base.
    func testRemovingTypedLinesGivesTheEarlierStateBack() {
        var resolution = MergeResolution(document: document)
        let open = resolution
        resolution.edit(1..<2, with: ["b mine"])
        XCTAssertTrue(resolution.isResolved(0))
        resolution.edit(1..<2, with: ["b"])
        XCTAssertEqual(resolution, open)
        resolution.edit(1..<1, with: ["added"])
        resolution.edit(1..<2, with: [])
        XCTAssertEqual(resolution, open, "Nothing is left to ask about")

        resolution.take(.theirs, at: 0)
        let taken = resolution
        resolution.edit(1..<2, with: [])
        resolution.edit(1..<1, with: ["b theirs"])
        XCTAssertEqual(resolution, taken)
        XCTAssertTrue(resolution.isTaken(.theirs, at: 0))
    }

    func testUndoingAnEditAcrossSegmentsKeepsWhatWasTypedInThemBefore() {
        var resolution = MergeResolution(document: document)
        resolution.edit(0..<1, with: ["a typed"])
        resolution.edit(2..<3, with: ["c typed"])
        let before = resolution
        resolution.edit(0..<4, with: ["joined"])
        XCTAssertEqual(resolution.openConflicts, 0)
        resolution.edit(0..<1, with: ["joined more"])
        resolution.edit(0..<1, with: ["joined"])
        resolution.edit(0..<1, with: ["a typed", "b", "c typed", "d theirs"])
        XCTAssertEqual(resolution, before)
        XCTAssertFalse(resolution.isResolved(0))
    }

    /// The line after the conflict reads like its base, so the lines alone fit both.
    func testDeletingAndUndoingALineBesideAConflictLeavesItOpen() {
        let document = MergeDocument(regions: [
            .same(["a"]),
            .change(MergeChange(base: ["}"], ours: ["ours"], theirs: ["theirs"], kind: .conflict)),
            .same(["}", "c"]),
        ], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        resolution.edit(3..<4, with: ["c typed"])
        let before = resolution
        resolution.edit(2..<3, with: [])
        XCTAssertFalse(resolution.isResolved(0))
        resolution.edit(2..<2, with: ["}"])
        XCTAssertEqual(resolution, before)
        resolution.edit(2..<2, with: ["added beside the conflict"])
        XCTAssertFalse(resolution.isResolved(0))
    }

    /// The deleted line and the typed one read the same, but undoing the typed one must not reach into the conflict between them.
    func testALineTypedElsewhereIsNotTheUndoOfADeletedOne() {
        let document = MergeDocument(regions: [
            .same(["a"]),
            .change(MergeChange(base: [""], ours: ["ours"], theirs: ["theirs"], kind: .conflict)),
            .same(["}"]),
            .change(MergeChange(base: ["}", "}"], ours: ["our end"], theirs: ["their end"], kind: .conflict)),
            .same(["c"]),
        ], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        resolution.edit(2..<3, with: [])
        resolution.edit(4..<4, with: ["}"])
        resolution.edit(4..<5, with: [])
        XCTAssertFalse(resolution.isResolved(1))
        XCTAssertEqual(resolution.sameEdits[2], [])
    }

    /// Typing one conflict's lines back by hand leaves the undo of a later edit elsewhere intact.
    func testOpeningOneConflictByHandKeepsTheUndoOfAnother() {
        let document = MergeDocument(regions: [
            .same(["a"]),
            .change(MergeChange(base: ["b"], ours: ["ours"], theirs: ["theirs"], kind: .conflict)),
            .same(["c"]),
            .change(MergeChange(base: ["d", "e"], ours: ["our end"], theirs: ["their end"], kind: .conflict)),
        ], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        resolution.edit(3..<5, with: ["x"])
        resolution.edit(0..<2, with: ["joined", "lines"])
        resolution.edit(3..<4, with: ["d", "e"])
        XCTAssertFalse(resolution.isResolved(1))
        resolution.edit(0..<2, with: ["a", "b"])
        XCTAssertEqual(resolution, MergeResolution(document: document))
    }

    /// The typed line gives an earlier text back, and with it the earlier state; undoing it takes that away again.
    func testUndoingALineThatGaveAnEarlierTextBack() {
        let document = MergeDocument(regions: [
            .same(["b"]),
            .change(MergeChange(base: [], ours: ["ours"], theirs: ["theirs"], kind: .conflict)),
            .same(["c"]),
        ], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        resolution.edit(1..<1, with: [""])
        XCTAssertTrue(resolution.isResolved(0))
        resolution.edit(0..<2, with: [""])
        let before = resolution
        resolution.edit(0..<0, with: ["b"])
        resolution.edit(0..<1, with: [])
        XCTAssertEqual(resolution, before)
    }

    /// Undoing the deletion of the line above an empty conflict looks like typing that line into the conflict, which was done and undone before.
    func testUndoingADeletionBesideAConflictLeavesItOpen() {
        let document = MergeDocument(regions: [
            .same(["a", "b"]),
            .change(MergeChange(base: [], ours: ["ours"], theirs: ["theirs"], kind: .conflict)),
            .same(["c"]),
        ], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        resolution.edit(1..<2, with: [])
        let deleted = resolution
        resolution.edit(1..<1, with: ["x"])
        resolution.edit(1..<2, with: ["b"])
        resolution.edit(1..<2, with: [])
        XCTAssertEqual(resolution, deleted)
        resolution.edit(1..<1, with: ["b"])
        XCTAssertFalse(resolution.isResolved(0))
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
        theirsFirst.untake(.theirs, at: 0)
        XCTAssertEqual(theirsFirst.text, "one\nTWO main\nthree\n")
        theirsFirst.edit(3..<3, with: ["four"])
        theirsFirst.take(.theirs, at: 0)
        XCTAssertEqual(theirsFirst.text, "one\nTWO main\nTWO feature\nthree\nfour\n", "typed lines outside the change stay")
    }
}
