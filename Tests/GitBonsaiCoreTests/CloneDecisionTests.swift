import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// A clone from a fixture remote: the options reach git, and a failure comes back to the caller.
final class CloneDecisionTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var destination: FilePath!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        destination = FilePath(fixture.repo.url.deletingLastPathComponent().appendingPathComponent("clone").path)
    }

    override func tearDown() async throws {
        fixture.remove()
    }

    private var clone: CloneUseCase { CloneUseCase(gitPath: TestGitEnvironment.gitPath, trace: TraceSink(subsystem: "app.gitbonsai.tests")) }

    func testCloneChecksOutTheChosenBranch() async throws {
        try await clone.run(url: fixture.origin.path, to: destination, options: CloneOptions(branch: "feature")) { _ in }

        let cloned = FixtureRepo(existing: URL(fileURLWithPath: destination.string))
        XCTAssertEqual(try cloned.git("branch", "--show-current"), "feature")
        XCTAssertEqual(try cloned.objectName("HEAD"), fixture.feature)
        XCTAssertEqual(try cloned.git("rev-parse", "--abbrev-ref", "feature@{upstream}"), "origin/feature")
    }

    func testCloneOfAMissingRepositoryThrows() async throws {
        let missing = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("missing.git").path
        do {
            try await clone.run(url: missing, to: destination, options: CloneOptions()) { _ in }
            XCTFail("cloning a missing repository succeeded")
        } catch is CancellationError {
            XCTFail("a failure is no cancellation")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appending(".git").string))
    }
}
