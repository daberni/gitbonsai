import Foundation
import GitBonsaiTestSupport
import System
import XCTest
@testable import GitEngine

/// git itself decides in these tests which files a written rule ignores.
final class IgnoreRuleTests: XCTestCase {
    private var repo: FixtureRepo!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "ignore")
        try repo.commit("base", file: "tracked.txt", contents: "x\n")
    }

    override func tearDown() async throws {
        repo.remove()
    }

    private func worktree() async throws -> Worktree {
        try await Worktree.open(containing: FilePath(repo.path))
    }

    private func gitignore() throws -> String {
        String(decoding: try Data(contentsOf: repo.url.appendingPathComponent(".gitignore")), as: UTF8.self)
    }

    /// The untracked files git still reports, without the `.gitignore` itself.
    private func untracked(in repo: FixtureRepo? = nil) throws -> Set<String> {
        Set(try (repo ?? self.repo).git("ls-files", "--others", "--exclude-standard", "-z").split(separator: "\0").map(String.init)).subtracting([".gitignore"])
    }

    /// Each awkward name is ignored alone while the names its unescaped rule would also match, or match instead, stay.
    func testAFileRuleIgnoresExactlyThatFile() async throws {
        let names = ["#comment", "!important", "star*.txt", "what?.txt", "set[ab].txt", "back\\slash.txt", "two spaces  ", " leading", "tab\t", "ünïcode 名前.txt", "*\u{301}mark", "plain.txt"]
        let neighbours = ["comment", "important", "starfish.txt", "whatX.txt", "seta.txt", "backslash.txt", "two spaces", "two spaces ", "leading", "tab", "xmark", "deep/plain.txt", "deep/#comment"]
        for name in names + neighbours { try repo.write(name, "x\n") }
        let all = try untracked()
        XCTAssertEqual(all.count, names.count + neighbours.count)
        let worktree = try await worktree()
        for name in names {
            try worktree.ignore([.file(name)])
            XCTAssertEqual(try untracked(), all.subtracting([name]), "\(name.debugDescription) by \(IgnoreRule.file(name).pattern.debugDescription)")
            try FileManager.default.removeItem(at: repo.url.appendingPathComponent(".gitignore"))
        }
        try worktree.ignore(names.map { .file($0) })
        XCTAssertEqual(try untracked(), Set(neighbours))
    }

    func testAnExtensionRuleAppliesInEveryFolder() async throws {
        for name in ["a.log", "deep/down/b.log", "a.logs", "log", "x.l[o]g", "y.l[o]g", "z.log "] { try repo.write(name, "x\n") }
        try await worktree().ignore([.fileExtension("log")])
        XCTAssertEqual(try untracked(), ["a.logs", "log", "x.l[o]g", "y.l[o]g", "z.log "])
        try await worktree().ignore([.fileExtension("l[o]g"), .fileExtension("log ")])
        XCTAssertEqual(try untracked(), ["a.logs", "log"])
    }

    /// Only the folder at that path, not one of the same name elsewhere nor a file of that name.
    func testAFolderRuleIgnoresThatFolderOnly() async throws {
        for name in ["build/a", "build/deep/b", "src/build/c", "odd [x] /d", "odd x /e"] { try repo.write(name, "x\n") }
        try await worktree().ignore([.folder("build/"), .folder("odd [x] ")])
        XCTAssertEqual(try untracked(), ["src/build/c", "odd x /e"])
    }

    /// git lists a repository inside the working tree as one entry with a trailing slash.
    func testARepositoryInsideTheWorkingTree() async throws {
        let inner = try FixtureRepo(at: repo.url.appendingPathComponent("inner"))
        try inner.commit("inner", file: "x.txt", contents: "x\n")
        XCTAssertEqual(try untracked(), ["inner/"])
        try await worktree().ignore([.file("inner/")])
        XCTAssertEqual(try untracked(), [])
    }

    func testTheFileKeepsItsContent() async throws {
        let worktree = try await worktree()
        try worktree.ignore([.file("a")])
        XCTAssertEqual(try gitignore(), "/a\n", "created")
        try repo.write(".gitignore", "# mine\n*.o")
        try worktree.ignore([.file("a"), .file("b")])
        XCTAssertEqual(try gitignore(), "# mine\n*.o\n/a\n/b\n", "a missing final line ending is added")

        try repo.write(".gitignore", "# mine\r\n*.o\r\n")
        for name in ["a", "x.o"] { try repo.write(name, "x\n") }
        try worktree.ignore([.file("a")])
        XCTAssertEqual(try gitignore(), "# mine\r\n*.o\r\n/a\n", "git reads both line endings in one file")
        XCTAssertEqual(try untracked(), [])

        let latin1 = Data([0x23, 0xE4, 0x0A])
        try latin1.write(to: repo.url.appendingPathComponent(".gitignore"))
        try worktree.ignore([.file("a")])
        XCTAssertEqual(try Data(contentsOf: repo.url.appendingPathComponent(".gitignore")), latin1 + Data("/a\n".utf8), "bytes that are not UTF-8 stay")
    }

    /// A later `!` rule takes the first one back, so only a new one at the end ignores the file.
    func testARuleTakenBackIsWrittenAgain() async throws {
        try repo.write(".gitignore", "/a.log\n!*.log\n")
        try repo.write("a.log", "x\n")
        XCTAssertEqual(try untracked(), ["a.log"])
        try await worktree().ignore([.file("a.log")])
        XCTAssertEqual(try gitignore(), "/a.log\n!*.log\n/a.log\n")
        XCTAssertEqual(try untracked(), [])
    }

    /// The rule goes to the linked worktree's own `.gitignore`; the main one keeps its files.
    func testALinkedWorktreeGetsItsOwnRule() async throws {
        let linked = FixtureRepo(existing: repo.url.deletingLastPathComponent().appendingPathComponent(repo.url.lastPathComponent + "-linked"))
        try repo.git("worktree", "add", "-q", "-b", "side", linked.path)
        defer { linked.remove() }
        try linked.write("a", "x\n")
        try repo.write("a", "x\n")
        try await Worktree.open(containing: FilePath(linked.path)).ignore([.file("a")])
        XCTAssertEqual(try untracked(in: linked), [])
        XCTAssertEqual(try untracked(), ["a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.url.appendingPathComponent(".gitignore").path))
    }

    /// An unreadable file is left alone instead of being replaced.
    func testAnUnreadableFileFails() async throws {
        try repo.write(".gitignore", "/a\n")
        let path = repo.url.appendingPathComponent(".gitignore").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let worktree = try await worktree()
        XCTAssertThrowsError(try worktree.ignore([.file("b")]))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertEqual(try gitignore(), "/a\n")
    }
}
