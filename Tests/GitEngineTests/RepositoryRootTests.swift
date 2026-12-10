import GitBonsaiTestSupport
import System
import XCTest
@testable import GitEngine

final class RepositoryRootTests: XCTestCase {
    func testSubfolderResolvesToRootAndPlainFolderThrows() async throws {
        let fixture = try FixtureRepo(name: "bonsai ü")
        defer { fixture.remove() }
        try fixture.write("nested/deep ü/file.txt", "x\n")
        let expected = URL(fileURLWithPath: fixture.path).resolvingSymlinksInPath().path

        let worktree = try await Worktree.open(containing: FilePath(fixture.path + "/nested/deep ü"))
        XCTAssertEqual(URL(fileURLWithPath: worktree.path.string).resolvingSymlinksInPath().path, expected)
        XCTAssertEqual(worktree.repository.name, fixture.url.lastPathComponent)

        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        do {
            _ = try await Worktree.open(containing: FilePath(plain.path))
            XCTFail("expected GitError for a folder outside any repository")
        } catch is GitError {}
    }

    /// A tab on a linked worktree is named after the repository, not after the worktree's folder.
    func testLinkedWorktreeIsNamedAfterItsRepository() async throws {
        let fixture = try FixtureRepo(name: "main")
        defer { fixture.remove() }
        let first = try fixture.commit("first")
        let linked = fixture.url.deletingLastPathComponent().appendingPathComponent("gitbonsai-linked-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: linked) }
        try fixture.git("worktree", "add", "-q", "--detach", linked, first)

        let worktree = try await Worktree.open(containing: FilePath(linked))
        XCTAssertEqual(URL(fileURLWithPath: worktree.path.string).resolvingSymlinksInPath().path, URL(fileURLWithPath: linked).resolvingSymlinksInPath().path)
        XCTAssertEqual(worktree.repository.name, fixture.url.lastPathComponent)
    }

    /// git keeps a submodule's repository under the superproject's `.git/modules`.
    func testSubmoduleIsNamedByItsOwnDirectory() {
        let location = Worktree.parseLocation(Data("/work/app/vendor/tool\n/work/app/.git/modules/vendor/tool\n".utf8))
        XCTAssertEqual(location.map { Repository(commonDirectory: $0.commonDirectory).name }, "tool")
        XCTAssertNil(Worktree.parseLocation(Data("".utf8)))
    }
}
