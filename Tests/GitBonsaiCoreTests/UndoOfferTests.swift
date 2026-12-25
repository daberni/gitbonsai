import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Which writes offer Undo: only those whose refs could be read before and after.
@MainActor
final class UndoOfferTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUp() async throws {
        fixture = try FixtureRepo()
        try fixture.commit("one")
        try fixture.git("branch", "topic")
        try fixture.commit("two")
    }

    override func tearDown() async throws {
        fixture?.remove()
    }

    /// Moves `topic` to HEAD while reads of it fail as long as `.git/wrapped-git.fail` exists; returns the operation offered for undo.
    private func moveTopic(failing: (_ marker: URL, _ whileMoving: Bool) throws -> Void) async throws -> UndoHistory.Offer? {
        let git = try fixture.git(running: """
        case " $* " in
            *" rev-parse "*" refs/heads/topic "*|*" for-each-ref "*" refs/heads/topic "*) [ -e "$0.fail" ] && { echo "fatal: read failed" >&2; exit 128; } ;;
        esac
        """)
        let marker = URL(fileURLWithPath: git.string + ".fail")
        let loaded = try await LoadedRepository(fixture, gitPath: git)
        defer { loaded.loader.close() }
        try failing(marker, false)
        try await loaded.context.write(undo: .branch(.localBranch("topic")), operation: "git update-ref") {
            try failing(marker, true)
            try fixture.git("update-ref", "refs/heads/topic", "HEAD")
        }
        XCTAssertEqual(try fixture.objectName("topic"), try fixture.objectName("HEAD"), "the operation runs")
        return loaded.context.undoOffer
    }

    func testAMovedBranchOffersUndo() async throws {
        let offer = try await moveTopic { _, _ in }
        XCTAssertNotNil(offer)
    }

    /// A branch that could not be read looked as if it had not existed, and Undo deleted it.
    func testNoUndoWhenTheRefsCannotBeReadBefore() async throws {
        let offer = try await moveTopic { marker, whileMoving in
            if whileMoving { try FileManager.default.removeItem(at: marker) } else { try Data().write(to: marker) }
        }
        XCTAssertNil(offer)
    }

    func testNoUndoWhenTheRefsCannotBeReadAfterwards() async throws {
        let offer = try await moveTopic { marker, whileMoving in
            if whileMoving { try Data().write(to: marker) }
        }
        XCTAssertNil(offer)
    }
}
