import GitBonsaiTestSupport
import System
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// The panel view models own their loads: they report what to show through events, keep what never changes, and report nothing for a load that a newer one replaced or that was cancelled.
@MainActor
final class PanelViewModelTests: XCTestCase {
    private var repo: FixtureRepo!
    private var worktree: Worktree!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "panel-models")
        try repo.commit("first", file: "a.txt", contents: "one\n")
        try repo.write("b.txt", "two\n")
        try repo.commit("second", file: "a.txt", contents: "one\nmore\n")
        worktree = try await Worktree.open(containing: FilePath(repo.path))
    }

    override func tearDown() async throws {
        repo.remove()
        try await super.tearDown()
    }

    private func commit(_ revision: String) async throws -> Commit {
        let read = await worktree.repository.readCommit(Revision(revision))
        return try XCTUnwrap(read)
    }

    /// Collects a model's events until `count` arrived, then waits a little longer so a late, wrong event would show up too.
    private final class Recorder<Event> {
        var events: [Event] = []
        let arrived: XCTestExpectation

        init(expecting count: Int) {
            arrived = XCTestExpectation(description: "events")
            arrived.expectedFulfillmentCount = count
            arrived.assertForOverFulfill = false
        }

        func record(_ event: Event) {
            events.append(event)
            arrived.fulfill()
        }
    }

    private func settle<Event>(_ recorder: Recorder<Event>) async {
        await fulfillment(of: [recorder.arrived], timeout: 10)
        try? await Task.sleep(for: .milliseconds(300))
    }

    private var noDeadline: ContinuousClock.Instant { .now + .seconds(60) }

    // MARK: Detail

    private func detailModel(_ recorder: Recorder<DetailViewModel.Event>) -> DetailViewModel {
        let model = DetailViewModel(worktree: worktree)
        model.onEvent = { recorder.record($0) }
        return model
    }

    private func committedPaths(_ events: [DetailViewModel.Event]) -> [[String]] {
        events.compactMap { if case .commitFiles(_, .success(let files)) = $0 { files.all.map(\.path).sorted() } else { nil } }
    }

    func testCommitFilesLoad() async throws {
        let recorder = Recorder<DetailViewModel.Event>(expecting: 1)
        let model = detailModel(recorder)
        model.showCommit(try await commit("HEAD"), isStash: false, slowAfter: noDeadline)
        await settle(recorder)
        XCTAssertEqual(committedPaths(recorder.events), [["a.txt", "b.txt"]])
    }

    /// A commit never changes, so its files are not read again: they still come after the repository is gone, and at once.
    func testCommitFilesAreKept() async throws {
        let recorder = Recorder<DetailViewModel.Event>(expecting: 1)
        let model = detailModel(recorder)
        let head = try await commit("HEAD")
        model.showCommit(head, isStash: false, slowAfter: noDeadline)
        await settle(recorder)
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent(".git"))
        model.showCommit(head, isStash: false, slowAfter: noDeadline)
        XCTAssertEqual(committedPaths(recorder.events), [["a.txt", "b.txt"], ["a.txt", "b.txt"]])
    }

    /// Another commit shown before the first one's files arrived: only the second one reports.
    func testNewerCommitReplacesOlder() async throws {
        let recorder = Recorder<DetailViewModel.Event>(expecting: 1)
        let model = detailModel(recorder)
        let (first, second) = (try await commit("HEAD~1"), try await commit("HEAD"))
        model.showCommit(first, isStash: false, slowAfter: noDeadline)
        model.showCommit(second, isStash: false, slowAfter: noDeadline)
        await settle(recorder)
        let ids = recorder.events.compactMap { if case .commitFiles(let commit, _) = $0 { commit.id } else { nil } }
        XCTAssertEqual(ids, [second.id])
    }

    /// A deadline already passed reports the slow note before the files.
    func testSlowCommitReportsNoteFirst() async throws {
        let recorder = Recorder<DetailViewModel.Event>(expecting: 2)
        let head = try await commit("HEAD")
        let model = detailModel(recorder)
        model.showCommit(head, isStash: false, slowAfter: .now - .seconds(1))
        await settle(recorder)
        guard recorder.events.count == 2, case .commitFilesSlow(let id) = recorder.events[0], case .commitFiles = recorder.events[1] else { return XCTFail("\(recorder.events)") }
        XCTAssertEqual(id, head.id)
    }

    func testCancelledWorkingStatsReportNothing() async throws {
        try repo.write("a.txt", "changed\n")
        let recorder = Recorder<DetailViewModel.Event>(expecting: 1)
        let model = detailModel(recorder)
        model.showWorkingDirectory(untracked: [], isUpdate: true)
        model.cancel()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(recorder.events.isEmpty)
        model.showWorkingDirectory(untracked: [], isUpdate: true)
        await settle(recorder)
        guard case .workingStats(let stats) = recorder.events.last else { return XCTFail("\(recorder.events)") }
        XCTAssertNotNil(stats.unstaged["a.txt"])
    }

    // MARK: Diff

    private func diffModel(_ recorder: Recorder<DiffViewModel.Event>) -> DiffViewModel {
        let defaults = UserDefaults(suiteName: "app.gitbonsai.tests.\(UUID().uuidString)")!
        let model = DiffViewModel(worktree: worktree, trace: TraceSink(subsystem: "app.gitbonsai.tests"), preferences: DiffPreferences(defaults: defaults))
        model.onEvent = { recorder.record($0) }
        return model
    }

    private func reads(_ events: [DiffViewModel.Event]) -> [(FileSelection, DiffViewModel.Read)] {
        events.flatMap { event -> [(FileSelection, DiffViewModel.Read)] in
            guard case .read(let update) = event else { return [] }
            return update.results.compactMap { file, result in (try? result.get()).map { (file, $0) } }
        }
    }

    func testDiffReads() async throws {
        let recorder = Recorder<DiffViewModel.Event>(expecting: 1)
        let selection = FileSelection(path: "a.txt", originalPath: nil, source: .commit(try await commit("HEAD")))
        let model = diffModel(recorder)
        model.show([selection])
        await settle(recorder)
        let added = reads(recorder.events).first?.1.diff?.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text)
        XCTAssertEqual(added, ["more"])
    }

    /// The view moved on to another file: only the last read reports.
    func testNewerDiffReadReplacesOlder() async throws {
        let recorder = Recorder<DiffViewModel.Event>(expecting: 1)
        let model = diffModel(recorder)
        let head = try await commit("HEAD")
        model.show([FileSelection(path: "a.txt", originalPath: nil, source: .commit(head))])
        model.show([FileSelection(path: "b.txt", originalPath: nil, source: .commit(head))])
        await settle(recorder)
        XCTAssertEqual(reads(recorder.events).map(\.0.path), ["b.txt"])
    }

    // MARK: Conflict

    private func makeConflict() throws {
        try repo.git("switch", "-q", "-c", "side", "HEAD~1")
        try repo.commit("theirs", file: "a.txt", contents: "one\ntheirs\n")
        try repo.git("switch", "-q", "main")
        XCTAssertThrowsError(try repo.git("merge", "-q", "side"))
    }

    private func conflictModel(_ recorder: Recorder<ConflictModel.Event>) -> ConflictModel {
        let model = ConflictModel(worktree: worktree)
        model.onEvent = { recorder.record($0) }
        return model
    }

    func testConflictLoads() async throws {
        try makeConflict()
        let recorder = Recorder<ConflictModel.Event>(expecting: 1)
        let model = conflictModel(recorder)
        model.show(path: "a.txt", isResolved: false)
        await settle(recorder)
        guard recorder.events.count == 1, case .loaded(let conflict, _, _, _) = recorder.events[0] else { return XCTFail("\(recorder.events)") }
        XCTAssertEqual(conflict.path, "a.txt")
    }

    /// A path without conflict says so instead of failing.
    func testPathWithoutConflictReportsNoConflict() async throws {
        let recorder = Recorder<ConflictModel.Event>(expecting: 1)
        let model = conflictModel(recorder)
        model.show(path: "a.txt", isResolved: false)
        await settle(recorder)
        guard recorder.events.count == 1, case .noConflict(let path) = recorder.events[0] else { return XCTFail("\(recorder.events)") }
        XCTAssertEqual(path, "a.txt")
    }

    /// The check reports a file once its stages are gone, and nothing while it is still unmerged.
    func testCheckResolvedReportsOnlyResolvedFiles() async throws {
        try makeConflict()
        let recorder = Recorder<ConflictModel.Event>(expecting: 1)
        let model = conflictModel(recorder)
        model.checkResolved("a.txt")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(recorder.events.isEmpty)
        try repo.git("add", "a.txt")
        model.checkResolved("a.txt")
        await settle(recorder)
        guard recorder.events.count == 1, case .resolved(let path) = recorder.events[0] else { return XCTFail("\(recorder.events)") }
        XCTAssertEqual(path, "a.txt")
    }

    func testCancelledConflictLoadReportsNothing() async throws {
        try makeConflict()
        let recorder = Recorder<ConflictModel.Event>(expecting: 1)
        let model = conflictModel(recorder)
        model.show(path: "a.txt", isResolved: false)
        model.cancel()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(recorder.events.isEmpty)
    }
}
