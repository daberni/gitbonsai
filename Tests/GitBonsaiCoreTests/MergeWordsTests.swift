import Foundation
import System
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
final class MergeWordsTests: XCTestCase {
    func testResolvesFilesWhoseConflictsAreSimpleAndKeepsTheOthersConflicted() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("simple.txt", "let greeting = hello(name)\nshared\n")
        try fixture.write("real.txt", "let greeting = hello(name)\n")
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", "base")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.write("simple.txt", "let greeting = hello(fullName)\nshared\n")
        try fixture.write("real.txt", "let greeting = hi(name)\n")
        try fixture.git("commit", "-q", "-am", "feature")
        try fixture.git("switch", "-q", "main")
        try fixture.write("simple.txt", "var greeting = hello(name)\nshared\nend\n")
        try fixture.write("real.txt", "let greeting = hey(name)\n")
        try fixture.git("commit", "-q", "-am", "main")
        XCTAssertThrowsError(try fixture.git("merge", "feature"), "the merge stops on conflicts")

        let loaded = try await LoadedRepository(fixture)
        let useCase = ConflictResolutionUseCase(context: loaded.context)
        var sessions: [String: ConflictSession] = [:]
        let resolved = try await useCase.mergeWords(in: ["real.txt", "simple.txt"]) { conflict, document, _ in
            let session = ConflictSession(conflict: conflict, document: document, sides: loaded.state.conflictSides, states: [], file: nil)
            sessions[conflict.path] = session
            return session
        }

        XCTAssertEqual(resolved, ["simple.txt"])
        XCTAssertEqual(try String(contentsOf: fixture.url.appendingPathComponent("simple.txt"), encoding: .utf8), "var greeting = hello(fullName)\nshared\nend\n", "the word merge and main's own change are both in the result")
        let stages = try await loaded.context.worktree.conflictStages()
        XCTAssertNil(stages["simple.txt"], "the resolved file is staged")
        XCTAssertNotNil(stages["real.txt"], "the real conflict stays unmerged")
        XCTAssertEqual(sessions["real.txt"]?.resolution.openConflicts, 1, "the real conflict stays open in its session")
    }

    func testAFailedLookupLeavesWordMergesUnknownAndTheNextLookupFindsThem() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("simple.txt", "let greeting = hello(name)\n")
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", "base")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.write("simple.txt", "let greeting = hello(fullName)\n")
        try fixture.git("commit", "-q", "-am", "feature")
        try fixture.git("switch", "-q", "main")
        try fixture.write("simple.txt", "var greeting = hello(name)\n")
        try fixture.git("commit", "-q", "-am", "main")
        XCTAssertThrowsError(try fixture.git("merge", "feature"), "the merge stops on conflicts")

        let loaded = try await LoadedRepository(fixture)
        let worktree = loaded.context.worktree
        let conflict = try await worktree.conflict(at: "simple.txt")
        guard case .text(let document) = conflict.content else { return XCTFail("a text conflict") }
        let session = ConflictSession(conflict: conflict, document: document, sides: loaded.state.conflictSides, states: [], file: nil)
        XCTAssertNil(session.openWordMerges, "unknown before any lookup")

        let missing = fixture.url.appendingPathComponent("missing").path
        let broken = Worktree(path: FilePath(missing), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(missing)))
        await session.findWordMerges(in: broken)
        XCTAssertNil(session.openWordMerges, "a failed git call is not git saying no conflict is simple")

        await session.findWordMerges(in: worktree)
        XCTAssertEqual(session.openWordMerges?.count, 1, "the next lookup asks again and finds the merge")
    }
}
