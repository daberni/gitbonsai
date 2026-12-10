import Foundation
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Making, applying, popping, dropping and branching off a stash: what each asks, what each answer does to the stash list and the working tree, and that no answer changes nothing.
@MainActor
final class StashDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        repo = try FixtureRepo()
        try repo.commit("base", contents: "base\n")
        loaded = try await LoadedRepository(repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private func read(_ file: String) throws -> String {
        try String(contentsOf: repo.url.appendingPathComponent(file), encoding: .utf8)
    }

    private func exists(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: repo.url.appendingPathComponent(file).path)
    }

    private func stashList() throws -> [String] {
        try repo.git("stash", "list", "--format=%gs").split(separator: "\n").map(String.init)
    }

    /// A stash of `file.txt` as `stashed`, made outside the app and loaded into the tab.
    private func makeStash(_ stashed: String = "stashed\n") async throws -> StashEntry {
        try repo.write("file.txt", stashed)
        try repo.git("stash", "push", "-q", "-m", "saved")
        await loaded.loader.refresh()
        return try XCTUnwrap(loaded.state.snapshot.stashes.first)
    }

    // MARK: Creating a stash

    private func createStash(_ spy: CreateStashSpy) async -> CreateStashUseCase {
        await loaded.loader.refresh()
        let create = CreateStashUseCase(context: loaded.context)
        create.delegate = spy
        return create
    }

    func testStashWithMessageChangesNothingWithoutAnAnswer() async throws {
        try repo.write("file.txt", "edited\n")
        let spy = CreateStashSpy()
        let create = await createStash(spy)
        create.stashWithMessage()
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked, 1)
        XCTAssertEqual(try stashList(), [])
        XCTAssertEqual(try read("file.txt"), "edited\n")
        XCTAssertTrue(spy.stashed.isEmpty)
    }

    /// Tracked changes go into the stash under the given message; an untracked file stays unless it was asked along.
    func testStashWithMessageLeavesUntrackedFilesUnlessIncluded() async throws {
        try repo.write("file.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        let spy = CreateStashSpy()
        spy.request = ("my message", false)
        let create = await createStash(spy)
        create.stashWithMessage()
        try await waitUntil { !spy.stashed.isEmpty }
        XCTAssertEqual(try stashList(), ["On main: my message"])
        XCTAssertEqual(try read("file.txt"), "base\n")
        XCTAssertTrue(exists("new.txt"))
        XCTAssertNotNil(spy.stashed.first ?? nil)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testStashWithMessageTakesUntrackedFilesWhenIncluded() async throws {
        try repo.write("file.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        let spy = CreateStashSpy()
        spy.request = (nil, true)
        let create = await createStash(spy)
        create.stashWithMessage()
        try await waitUntil { !spy.stashed.isEmpty }
        XCTAssertEqual(try stashList().count, 1)
        XCTAssertFalse(exists("new.txt"))
        XCTAssertEqual(try repo.git("status", "--porcelain"), "")
    }

    /// Without changes the rules block the stash before git runs, and the delegate hears only that nothing was done.
    func testStashNowDoesNothingWithoutChanges() async throws {
        let spy = CreateStashSpy()
        let create = await createStash(spy)
        create.stashNow(.includingUntracked) { _, subject in subject }
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try stashList(), [])
        XCTAssertTrue(spy.stashed.isEmpty)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testUndoOfAFreshStashBringsTheChangesBack() async throws {
        try repo.write("file.txt", "edited\n")
        let spy = CreateStashSpy()
        let create = await createStash(spy)
        create.stashNow(.tracked) { branch, subject in "WIP on \(branch ?? "-"): \(subject)" }
        try await waitUntil { spy.undo != nil }
        XCTAssertEqual(try stashList(), ["On main: WIP on main: base"])
        spy.undo?()
        try await waitUntil { spy.outcomes.count == 2 }
        XCTAssertEqual(spy.outcomes, [.succeeded, .succeeded])
        XCTAssertEqual(spy.undone, 1)
        XCTAssertEqual(try stashList(), [])
        XCTAssertEqual(try read("file.txt"), "edited\n")
    }

    /// Once the working tree changed after the stash, undo keeps the stash and says why.
    func testUndoKeepsTheStashWhenTheWorkingTreeChangedSince() async throws {
        try repo.write("file.txt", "edited\n")
        let spy = CreateStashSpy()
        let create = await createStash(spy)
        create.stashNow(.tracked) { _, subject in subject }
        try await waitUntil { spy.undo != nil }
        try repo.write("file.txt", "changed since\n")
        spy.undo?()
        try await waitUntil { spy.outcomes.count == 2 }
        XCTAssertEqual(spy.outcomes, [.succeeded, .failed])
        XCTAssertEqual(spy.notUndone, [.workingTreeChanged])
        XCTAssertEqual(try stashList().count, 1)
        XCTAssertEqual(try read("file.txt"), "changed since\n")
        XCTAssertEqual(spy.undone, 0)
    }

    // MARK: Applying and popping

    private func applyStash(_ spy: ApplyStashSpy) -> ApplyStashUseCase {
        let apply = ApplyStashUseCase(context: loaded.context)
        apply.delegate = spy
        return apply
    }

    func testApplyKeepsTheStashAndPopDropsIt() async throws {
        let stash = try await makeStash()
        let spy = ApplyStashSpy()
        applyStash(spy).apply(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(try read("file.txt"), "stashed\n")
        XCTAssertEqual(try stashList(), ["On main: saved"])

        try repo.git("checkout", "--", "file.txt")
        await loaded.loader.refresh()
        applyStash(spy).popNewest()
        try await waitUntil { spy.outcomes.count == 2 }
        XCTAssertEqual(spy.outcomes, [.succeeded, .succeeded])
        XCTAssertEqual(try stashList(), [])
        XCTAssertEqual(try read("file.txt"), "stashed\n")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A pop that conflicts with a local commit leaves conflict markers, keeps the stash and reports the failure as a pop.
    func testPopThatConflictsKeepsTheStashAndReportsIt() async throws {
        let stash = try await makeStash()
        try repo.commit("ours", contents: "ours\n")
        await loaded.loader.refresh()
        let spy = ApplyStashSpy()
        applyStash(spy).pop(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures.map(\.isPop), [true])
        XCTAssertEqual(try stashList(), ["On main: saved"])
        XCTAssertEqual(try repo.git("status", "--porcelain"), "UU file.txt")
    }

    /// git refuses to apply over a local edit of the same file and touches nothing.
    func testApplyOverALocalEditFailsAndLeavesTheEdit() async throws {
        let stash = try await makeStash()
        try repo.write("file.txt", "local\n")
        await loaded.loader.refresh()
        let spy = ApplyStashSpy()
        applyStash(spy).apply(stash)
        try await waitUntil { !spy.failures.isEmpty }
        XCTAssertEqual(spy.failures.map(\.isPop), [false])
        guard case .failed = spy.failures[0].failure else { return XCTFail("expected a refusal, got \(spy.failures[0].failure)") }
        XCTAssertEqual(try read("file.txt"), "local\n")
        XCTAssertEqual(try stashList(), ["On main: saved"])
    }

    // MARK: Dropping

    func testDropAsksAndKeepsTheStashOnNo() async throws {
        let stash = try await makeStash()
        let spy = DropStashSpy()
        let drop = DropStashUseCase(context: loaded.context)
        drop.delegate = spy
        drop.drop(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked, [stash])
        XCTAssertEqual(try stashList(), ["On main: saved"])
    }

    func testDropRemovesTheStashOnYes() async throws {
        let stash = try await makeStash()
        let spy = DropStashSpy()
        spy.drop = true
        let drop = DropStashUseCase(context: loaded.context)
        drop.delegate = spy
        drop.drop(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try stashList(), [])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    // MARK: Branching off a stash

    private func branchFromStash(_ spy: BranchFromStashSpy) -> BranchFromStashUseCase {
        let branch = BranchFromStashUseCase(context: loaded.context)
        branch.delegate = spy
        return branch
    }

    func testBranchFromStashChangesNothingWithoutAName() async throws {
        let stash = try await makeStash()
        let spy = BranchFromStashSpy()
        branchFromStash(spy).createBranch(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked, [stash])
        XCTAssertEqual(try repo.git("branch", "--format=%(refname:short)"), "main")
        XCTAssertEqual(try stashList(), ["On main: saved"])
    }

    /// The branch starts where the stash was made, is checked out with the changes in place, and the stash is gone.
    func testBranchFromStashChecksOutTheBranchAtTheStashBaseAndDropsTheStash() async throws {
        let base = try repo.objectName("HEAD")
        let stash = try await makeStash()
        try repo.commit("later", contents: "later\n")
        await loaded.loader.refresh()
        let spy = BranchFromStashSpy()
        spy.name = "from-stash"
        branchFromStash(spy).createBranch(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try stashList(), [])
        XCTAssertEqual(try repo.git("symbolic-ref", "--short", "HEAD"), "from-stash")
        XCTAssertEqual(try repo.objectName("HEAD"), base)
        XCTAssertEqual(try read("file.txt"), "stashed\n")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testBranchFromStashWithATakenNameFailsAndKeepsTheStash() async throws {
        let stash = try await makeStash()
        let spy = BranchFromStashSpy()
        spy.name = "main"
        branchFromStash(spy).createBranch(stash)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures.count, 1)
        XCTAssertEqual(try stashList(), ["On main: saved"])
        XCTAssertEqual(try read("file.txt"), "base\n")
    }
}

// MARK: - Spies

@MainActor
private final class CreateStashSpy: CreateStashDelegate {
    var request: (message: String?, includeUntracked: Bool)?
    private(set) var asked = 0
    /// Every stash reported made, nil for nothing to stash.
    private(set) var stashed: [NewStash?] = []
    private(set) var undo: (@MainActor () -> Void)?
    private(set) var undone = 0
    private(set) var notUndone: [StashUndoError] = []
    private(set) var failures: [CreateStashUseCase.Operation] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func stashNewStash() async -> (message: String?, includeUntracked: Bool)? {
        asked += 1
        return request
    }

    func stashDidStash(_ stash: NewStash?, undo: @escaping @MainActor () -> Void) {
        stashed.append(stash)
        self.undo = undo
    }

    func stashDidUndoStash(_ stash: NewStash) { undone += 1 }
    func stashDidNotUndoStash(_ stash: NewStash, because reason: StashUndoError) { notUndone.append(reason) }
    func stashDidFail(_ operation: CreateStashUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append(operation) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class ApplyStashSpy: ApplyStashDelegate {
    private(set) var failures: [(failure: ActionRunner.Failure, isPop: Bool)] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func stashApplyDidFail(_ failure: ActionRunner.Failure, isPop: Bool) { failures.append((failure, isPop)) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class DropStashSpy: DropStashDelegate {
    var drop = false
    private(set) var asked: [StashEntry] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func stashShouldDrop(_ stash: StashEntry) async -> Bool {
        asked.append(stash)
        return drop
    }

    func stashDropDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class BranchFromStashSpy: BranchFromStashDelegate {
    var name: String?
    private(set) var asked: [StashEntry] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func stashBranchName(for stash: StashEntry) async -> String? {
        asked.append(stash)
        return name
    }

    func stashBranchDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}
