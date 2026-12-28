import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// How much disk space git says a repository's objects take.
final class RepositorySizeTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo()
    }

    override func tearDown() {
        fixture.remove()
    }

    private func size() async throws -> Int64 {
        try await Worktree(opening: fixture.path).repository.objectsSize()
    }

    func testAnEmptyRepositoryTakesNothing() async throws {
        let empty = try await size()
        XCTAssertEqual(empty, 0)
    }

    func testCountsLooseAndPackedObjects() async throws {
        // Random bytes do not compress, so the size on disk is known roughly.
        let noise = (0..<200_000).map { _ in Character(UnicodeScalar(UInt8.random(in: 33...126))) }
        try fixture.commit("noise", file: "noise.txt", contents: String(noise))
        let loose = try await size()
        XCTAssertGreaterThan(loose, 100_000)
        XCTAssertLessThan(loose, 400_000)

        try fixture.git("gc", "-q", "--prune=now")
        let packed = try await size()
        XCTAssertGreaterThan(packed, 100_000)
        XCTAssertLessThan(packed, 400_000)
    }

    func testAddsBothSizesInKibibytes() {
        XCTAssertEqual(Repository.parseObjectsSize("count: 3\nsize: 12\nin-pack: 900\npacks: 1\nsize-pack: 2000\nprune-packable: 0\ngarbage: 0\nsize-garbage: 7\nalternate: /elsewhere/objects\n"), 2012 * 1024)
    }

    func testOutputWithoutSizesIsNoSize() {
        XCTAssertNil(Repository.parseObjectsSize("count: 3\n"))
        XCTAssertNil(Repository.parseObjectsSize(""))
    }
}
