import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Each remote keeps its own fetch state: a fetch updates only the remotes it reached, and a failure marks only the remote git could not fetch.
@MainActor
final class RemoteFetchStateTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
    }

    override func tearDown() async throws {
        loaded?.loader.close()
        fixture.remove()
    }

    private var origin: Remote { Remote("origin") }

    /// A second remote repository with origin's branches, at a URL of its own.
    private func mirrorPath() throws -> String {
        let path = fixture.origin.path + "-mirror.git"
        try fixture.repo.git("clone", "-q", "--bare", fixture.origin.path, path)
        return path
    }

    /// Adds a second remote, `mirror`, that reaches `url`, and loads the repository.
    private func load(mirror url: String) async throws {
        try fixture.repo.git("remote", "add", "mirror", url)
        loaded = try await LoadedRepository(fixture.repo)
    }

    private func fetch(_ variant: FetchVariant) async -> Error? {
        await FetchUseCase(context: loaded.context).fetch(variant)
    }

    func testFetchingOneRemoteUpdatesOnlyItsState() async throws {
        try await load(mirror: try mirrorPath())
        let error = await fetch(.remote(origin, prune: true))
        XCTAssertNil(error)
        XCTAssertNotNil(loaded.state.remoteFetch[origin].lastFetched)
        XCTAssertEqual(loaded.state.remoteFetch[Remote("mirror")], RemoteFetchStates.State(), "the other remote was not fetched")
    }

    func testFailureOfOneRemoteInAFetchOfAllMarksOnlyThatRemote() async throws {
        try await load(mirror: fixture.repo.path + "/missing")
        let error = await fetch(.allRemotes)
        XCTAssertNotNil(error)
        let mirror = loaded.state.remoteFetch[Remote("mirror")]
        XCTAssertNotNil(mirror.failure)
        XCTAssertNil(mirror.lastFetched)
        XCTAssertFalse(mirror.isRunning)
        XCTAssertNil(loaded.state.remoteFetch[origin].failure)
        XCTAssertNotNil(loaded.state.remoteFetch[origin].lastFetched, "origin was fetched although the other remote failed")
    }

    func testASuccessfulFetchClearsTheRemotesFailure() async throws {
        try await load(mirror: fixture.repo.path + "/missing")
        _ = await fetch(.remote(Remote("mirror"), prune: false))
        XCTAssertNotNil(loaded.state.remoteFetch[Remote("mirror")].failure)
        try fixture.repo.git("remote", "set-url", "mirror", try mirrorPath())
        let error = await fetch(.remote(Remote("mirror"), prune: false))
        XCTAssertNil(error)
        XCTAssertNil(loaded.state.remoteFetch[Remote("mirror")].failure)
        XCTAssertNotNil(loaded.state.remoteFetch[Remote("mirror")].lastFetched)
    }

    func testAFetchOutsideTheAppDatesTheRemotesFetchHeadNames() async throws {
        try fixture.repo.git("remote", "add", "mirror", try mirrorPath())
        try fixture.repo.git("fetch", "-q", "origin")
        loaded = try await LoadedRepository(fixture.repo)
        try await waitUntil { self.loaded.state.remoteFetch[self.origin].lastFetched != nil }
        XCTAssertNil(loaded.state.remoteFetch[Remote("mirror")].lastFetched, "FETCH_HEAD names only origin")
    }
}
