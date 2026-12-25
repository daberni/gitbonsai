import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// A merge commit against the merge git makes of its parents.
final class RemergeTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUp() async throws { fixture = try FixtureRepo() }
    override func tearDown() async throws { fixture.remove() }

    private func commitAll(_ message: String) throws {
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", message)
    }

    private func head() async throws -> Commit {
        let log = try await fixture.worktree.collectLog()
        return try XCTUnwrap(log.first)
    }

    /// Lists a resolved conflict, a file moved by hand and an edit git had no conflict for; not what merged by itself, nor a conflict committed as git left it.
    func testOnlyWhatDiffersFromGitsMerge() async throws {
        try fixture.configureHostile()
        let images = [Data([0x89, 0, 1]), Data([0x89, 0, 2]), Data([0x89, 0, 3]), Data([0x89, 0, 4])]
        func write(_ image: Data) throws { try image.write(to: fixture.url.appendingPathComponent("logo.png")) }
        for name in ["grüße 你好.txt", "quiet.txt", "kept.txt", "side.txt"] { try fixture.write(name, "one\n") }
        try fixture.write("moved.txt", "1\n2\n3\n4\n")
        try write(images[0])
        try commitAll("base")
        try fixture.git("switch", "-q", "-c", "side")
        for name in ["grüße 你好.txt", "kept.txt", "side.txt"] { try fixture.write(name, "theirs\n") }
        try write(images[1])
        try commitAll("side")
        try fixture.git("switch", "-q", "main")
        try fixture.write("grüße 你好.txt", "ours\n")
        try fixture.git("rm", "-q", "kept.txt")
        try write(images[2])
        try commitAll("main")
        _ = try? fixture.git("merge", "-q", "side")
        try fixture.write("grüße 你好.txt", "both\n")
        try fixture.write("quiet.txt", "edited\n")
        try fixture.git("mv", "moved.txt", "new.txt")
        try write(images[3])
        try commitAll("merge")

        let merge = try await head()
        let worktree = fixture.worktree
        let source = DiffSource.commit(merge, against: .automaticMerge)
        let files = try await worktree.repository.changedFiles(of: merge, against: .automaticMerge)
        XCTAssertEqual(Set(files.map(\.path)), ["grüße 你好.txt", "logo.png", "new.txt", "quiet.txt"])
        XCTAssertEqual(files.first { $0.path == "new.txt" }?.originalPath, "moved.txt")
        XCTAssertEqual(files.first { $0.path == "grüße 你好.txt" }?.stat, DiffStat(added: 1, removed: 5))

        let read = try await worktree.diff(of: "grüße 你好.txt", in: source)
        let lines = try XCTUnwrap(read).hunks.flatMap(\.lines)
        XCTAssertEqual(lines.filter { $0.kind == .added }.map(\.text), ["both"], "conflict markers are git's side only")
        XCTAssertEqual(lines.filter { $0.kind == .removed }.map { String($0.text.prefix(7)) }, ["<<<<<<<", "ours", "=======", "theirs", ">>>>>>>"])

        let logo = try await worktree.diff(of: "logo.png", in: source)
        let old = try XCTUnwrap(worktree.blobSides(of: XCTUnwrap(logo), in: source).old)
        let oldImage = try await worktree.blobData(at: old)
        XCTAssertEqual(oldImage, images[2], "git's merge keeps our version of a binary file")
    }

    func testCleanMergeDiffersInNothing() async throws {
        try fixture.commit("base", file: "a.txt")
        try fixture.git("switch", "-q", "-c", "side")
        try fixture.commit("side", file: "b.txt")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("main", file: "c.txt")
        try fixture.git("merge", "-q", "--no-ff", "-m", "merge", "side")
        let files = try await fixture.worktree.repository.changedFiles(of: try await head(), against: .automaticMerge)
        XCTAssertEqual(files, [])
    }
}
