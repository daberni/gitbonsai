import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// The banner's way forward follows the stopped operation: resolve, continue, or skip a step the resolution left empty.
@MainActor
final class OperationStepTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUp() async throws {
        fixture = try FixtureRepo()
        try fixture.commit("base", file: "f", contents: "base\n")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("Change f on feature", file: "f", contents: "feature\n")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("Change f on main", file: "f", contents: "main\n")
    }

    override func tearDown() async throws {
        fixture.remove()
    }

    private func step(_ repository: LoadedRepository) async -> CommandRules.OperationStep {
        await repository.loader.refresh()
        return CommandRules.operationStep(repository.state.commandState, stop: repository.state.operationProgress?.stop)
    }

    private func stopOnConflict(_ kind: OperationProgress.Kind) throws {
        switch kind {
        case .rebase:
            try fixture.git("switch", "-q", "feature")
            _ = try? fixture.git("rebase", "main")
        default:
            _ = try? fixture.git("cherry-pick", "feature")
        }
    }

    private func checkConflictSteps(_ kind: OperationProgress.Kind) async throws {
        try stopOnConflict(kind)
        let repository = try await LoadedRepository(fixture)
        XCTAssertEqual(repository.state.operationProgress?.kind, kind)
        let conflicted = await step(repository)
        XCTAssertEqual(conflicted, .resolve)

        try fixture.write("f", "feature\n")
        try fixture.git("add", "f")
        let changed = await step(repository)
        XCTAssertEqual(changed, .continue)

        // Resolved to what HEAD has: the step has nothing left to commit.
        try fixture.git("checkout", "HEAD", "--", "f")
        let empty = await step(repository)
        XCTAssertEqual(empty, .skip)
    }

    func testRebaseConflictStepResolvesThenContinuesOrSkips() async throws {
        try await checkConflictSteps(.rebase)
    }

    func testCherryPickConflictStepResolvesThenContinuesOrSkips() async throws {
        try await checkConflictSteps(.cherryPick)
    }

    func testEditStopContinuesEvenWithNothingStaged() async throws {
        let base = try fixture.objectName("main~1")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        var plan = RebasePlan(base: base, commits: try await worktree.rebaseRange(from: base, onto: base).commits)
        plan.steps[0].action = .edit
        _ = try await worktree.startInteractiveRebase(plan)
        let repository = try await LoadedRepository(fixture)
        XCTAssertEqual(repository.state.operationProgress?.isEditStop, true)
        let edit = await step(repository)
        XCTAssertEqual(edit, .continue)
    }
}
