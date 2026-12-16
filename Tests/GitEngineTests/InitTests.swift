import GitBonsaiTestSupport
import System
import Foundation
import XCTest
@testable import GitEngine

final class InitTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-init-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: base)
    }

    func testCreatesAMissingFolderAsAnEmptyRepository() async throws {
        let folder = base.appendingPathComponent("fresh/nested")
        try await Repository.initialize(at: FilePath(folder.path))
        let status = try FixtureRepo(existing: folder).git("status", "--porcelain=v2", "--branch")
        XCTAssertTrue(status.contains("# branch.oid (initial)"))
    }

    func testKeepsFilesAlreadyInTheFolderUntracked() async throws {
        let folder = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "notes".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try await Repository.initialize(at: FilePath(folder.path))
        let status = try FixtureRepo(existing: folder).git("status", "--porcelain=v2")
        XCTAssertEqual(status.trimmingCharacters(in: .whitespacesAndNewlines), "? notes.txt")
    }

    func testLeavesAnExistingRepositoryAsItIs() async throws {
        let repo = try FixtureRepo(at: base.appendingPathComponent("existing"))
        try repo.commit("one")
        let head = try repo.git("rev-parse", "HEAD")
        try await Repository.initialize(at: FilePath(repo.path))
        XCTAssertEqual(try repo.git("rev-parse", "HEAD"), head)
    }
}
