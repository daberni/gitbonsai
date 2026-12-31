import Foundation
import GitBonsaiTestSupport
import System
import XCTest
@testable import GitEngine

/// Writing a file of the working tree from the editor.
final class FileContentsTests: XCTestCase {
    private var repo: FixtureRepo!
    private var worktree: Worktree!
    private var file: URL { repo.url.appendingPathComponent("a.txt") }
    private let old = Data("old\n".utf8)
    private let new = Data("new\n".utf8)

    override func setUp() async throws {
        repo = try FixtureRepo(name: "file-contents")
        try repo.commit("base", file: "a.txt", contents: "old\n")
        worktree = Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(repo.url.appendingPathComponent(".git").path)))
    }

    override func tearDown() async throws {
        repo.remove()
    }

    private func assertFailure(_ expected: WorkingTreeFileError, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? WorkingTreeFileError, expected, line: line) }
    }

    func testAWriteKeepsPermissionsAndShowsInTheStatus() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        try worktree.write(new, toFile: "a.txt", replacing: old)
        XCTAssertEqual(try worktree.contents(ofFile: "a.txt"), new)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual(try repo.git("status", "--porcelain"), " M a.txt")
    }

    func testAFileChangedOrDeletedMeanwhileIsNotWritten() throws {
        try repo.write("a.txt", "theirs\n")
        assertFailure(.changedOnDisk) { try worktree.write(new, toFile: "a.txt", replacing: old) }
        XCTAssertEqual(try Data(contentsOf: file), Data("theirs\n".utf8))
        try worktree.write(new, toFile: "a.txt", replacing: nil)
        XCTAssertEqual(try Data(contentsOf: file), new)

        try FileManager.default.removeItem(at: file)
        assertFailure(.changedOnDisk) { try worktree.write(new, toFile: "a.txt", replacing: new) }
        XCTAssertThrowsError(try worktree.contents(ofFile: "a.txt")) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile) }
        try worktree.write(new, toFile: "a.txt", replacing: nil)
        XCTAssertEqual(try Data(contentsOf: file), new)
    }

    func testAFailedWriteLeavesTheFile() throws {
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        XCTAssertThrowsError(try worktree.write(new, toFile: "a.txt", replacing: old)) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        // The folder takes no new entry, so the finished file cannot take the place of the old one.
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: repo.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.path) }
        XCTAssertThrowsError(try worktree.write(new, toFile: "a.txt", replacing: old))
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    func testASymbolicLinkIsNeitherReadNorReplaced() throws {
        let link = repo.url.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.txt")
        assertFailure(.notAFile) { _ = try worktree.contents(ofFile: "link.txt") }
        assertFailure(.notAFile) { try worktree.write(new, toFile: "link.txt", replacing: nil) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "a.txt")
        XCTAssertEqual(try Data(contentsOf: file), old)
    }
}
