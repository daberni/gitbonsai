import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// An automatic fetch that hangs shows as the tab's running fetch, stops on cancel and is not joined by a second git fetch.
@MainActor
final class FetchActivityTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        // git starts upload-pack through the shell for a local remote; this one never answers, as a stalled connection.
        try fixture.repo.git("config", "remote.origin.uploadpack", "sleep 60; :")
        loaded = try await LoadedRepository(fixture.repo)
    }

    override func tearDown() async throws {
        loaded?.loader.close()
        fixture.remove()
    }

    private var activity: RemoteActivity { loaded.state.remoteActivity }

    private func waitUntilFetching() async throws {
        for _ in 0..<200 where !loaded.state.remoteFetch[Remote("origin")].isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(loaded.state.remoteFetch[Remote("origin")].isRunning)
    }

    func testCancelStopsAHangingAutomaticFetch() async throws {
        let useCase = FetchUseCase(context: loaded.context)
        let automatic = Task { await useCase.fetch(.allRemotes, background: true) }
        try await waitUntilFetching()
        XCTAssertEqual(activity.runningKinds, [.fetch], "the automatic fetch shows as running")

        let start = ContinuousClock.now
        activity.cancel(.fetch)
        let error = await automatic.value
        XCTAssertTrue(error is CancellationError, "a cancelled fetch reports no failure: \(String(describing: error))")
        XCTAssertLessThan(start.duration(to: .now), .seconds(10), "git was terminated instead of waited for")
        XCTAssertEqual(activity.runningKinds, [])
        XCTAssertFalse(loaded.state.remoteFetch[Remote("origin")].isRunning)
    }

    func testManualFetchAdoptsTheRunningAutomaticOne() async throws {
        let useCase = FetchUseCase(context: loaded.context)
        let automatic = Task { await useCase.fetch(.allRemotes, background: true) }
        try await waitUntilFetching()

        let manual = await useCase.fetch(.allRemotes)
        XCTAssertNil(manual, "the manual fetch returns at once instead of starting a second git fetch")
        XCTAssertEqual(activity.runningKinds, [.fetch])

        activity.cancel(.fetch)
        _ = await automatic.value
        XCTAssertFalse(activity.isActive)
    }
}
