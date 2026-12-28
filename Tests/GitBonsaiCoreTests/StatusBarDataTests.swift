import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// What the status bar shows and which git calls that costs: the running command, the time of the last one, the repository's size, failed reads and new Undo offers.
@MainActor
final class StatusBarDataTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        loaded = try await LoadedRepository(fixture.repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        fixture.remove()
    }

    private func sizeReads() async -> Int {
        await loaded.context.repository.commandLog.filter { $0.result.arguments.contains("count-objects") }.count
    }

    func testAWriteIsTheRunningCommandUntilItEnds() async throws {
        var changes = 0
        loaded.context.onWriteChange = { changes += 1 }
        XCTAssertNil(loaded.context.runningCommand)
        try await loaded.context.write(undo: nil, operation: "git add") {
            XCTAssertEqual(loaded.context.runningCommand?.line, "git add")
        }
        XCTAssertNil(loaded.context.runningCommand)
        XCTAssertEqual(changes, 2)
    }

    /// Staging while a fetch runs must not take the fetch's place.
    func testTheLongestRunningCommandIsNamed() async throws {
        let context = loaded.context
        await context.state.remoteActivity.run(.fetch, command: "git fetch origin") {
            try? await context.write(undo: nil, operation: "git add") {
                XCTAssertEqual(context.runningCommand?.line, "git fetch origin")
            }
        }
        XCTAssertNil(context.runningCommand)
    }

    func testTheNoteOfAWriteSaysHowLongItTook() async throws {
        await loaded.context.runner.perform(failed: nil, note: "git tag new") { _ in try await Task.sleep(for: .milliseconds(20)) }
        guard case .completed("git tag new", let elapsed)? = loaded.notes.first else { return XCTFail("\(loaded.notes)") }
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(20))
    }

    func testTheSizeIsReadOnlyWhenAskedForAndAgainAfterAFetch() async throws {
        let size = loaded.state.size
        await loaded.loader.refresh()
        var reads = await sizeReads()
        XCTAssertEqual(reads, 0, "nobody shows the size")

        size.readIfNeeded()
        try await waitUntil { size.bytes != nil }
        size.readIfNeeded()
        await loaded.loader.refresh()
        reads = await sizeReads()
        XCTAssertEqual(reads, 1)

        try fixture.repo.git("remote", "set-url", "origin", fixture.repo.path)
        let failure = await FetchUseCase(context: loaded.context).fetch(.allRemotes)
        XCTAssertNil(failure)
        reads = await sizeReads()
        XCTAssertEqual(reads, 1, "the fetch itself does not read it")
        size.readIfNeeded()
        for _ in 0..<200 where reads < 2 {
            try await Task.sleep(for: .milliseconds(20))
            reads = await sizeReads()
        }
        XCTAssertEqual(reads, 2)
    }

    func testANewOfferIsToldOnce() async throws {
        let undo = UndoHistory(context: loaded.context)
        var told: [String] = []
        var checks = 0
        undo.onNewOffer = { told.append($0.operation) }
        undo.onChange = { checks += 1 }
        undo.update()
        try await waitUntil { checks == 1 }
        XCTAssertEqual(told, [])

        try await loaded.context.write(undo: .reset(.keep), operation: "git reset --keep") { try await loaded.state.worktree.reset(to: "HEAD~1", mode: .keep) }
        for check in 2...3 {
            undo.update()
            try await waitUntil { checks == check }
        }
        XCTAssertEqual(told, ["git reset --keep"])
    }

    /// The end of the read used to report a loaded history right after the failure, which hid it.
    func testAReadThatGotNoRefsEndsWithTheFailure() async throws {
        let git = try fixture.repo.git(running: """
        case " $* " in *" for-each-ref "*) [ -e "$0.fail" ] && { echo "fatal: read failed" >&2; exit 128; } ;; esac
        """)
        let broken = try await LoadedRepository(fixture.repo, gitPath: git)
        defer { broken.loader.close() }
        try Data().write(to: URL(fileURLWithPath: git.string + ".fail"))
        var last: RepositoryLoader.Activity?
        broken.loader.onActivity = { last = $0 }
        await broken.loader.refresh()
        guard case .refsFailed? = last else { return XCTFail("refresh ended with \(String(describing: last))") }

        broken.loader.load()
        try await waitUntil { !broken.loader.isLoading }
        await Task.yield()
        guard case .refsFailed? = last else { return XCTFail("load ended with \(String(describing: last))") }

        try FileManager.default.removeItem(atPath: git.string + ".fail")
        await broken.loader.refresh()
        guard case .historyLoaded? = last else { return XCTFail("the next good read ended with \(String(describing: last))") }
    }
}
