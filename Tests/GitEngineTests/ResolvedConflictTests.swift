import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Unmerged files that are resolved in the working tree already, told apart from open conflicts.
final class ResolvedConflictTests: XCTestCase {
    private var repo: FixtureRepo!

    override func setUp() async throws { repo = try FixtureRepo(name: "resolved-conflict") }
    override func tearDown() async throws { repo.remove() }

    private func assert(open: Set<String>, resolved: Set<String>, _ message: String = "", line: UInt = #line) async throws {
        let status = try await repo.worktree.status()
        XCTAssertEqual(Set(status.openConflicts.map(\.path)), open, message, line: line)
        XCTAssertEqual(Set(status.resolvedConflicts.map(\.path)), resolved, message, line: line)
    }

    func testFilesResolvedByHandOrByRerereAreToldFromOpenOnes() async throws {
        let byHand = "größe ü.txt"
        try StoppedMergeFixture.make(in: repo, conflicts: [byHand, "open.txt"], replayed: ["new\nline.txt"])
        try await assert(open: [byHand, "open.txt"], resolved: ["new\nline.txt"])
        try repo.write(byHand, StoppedMergeFixture.resolution)
        try await assert(open: ["open.txt"], resolved: [byHand, "new\nline.txt"])

        let conflict = try await repo.worktree.resolvedConflict(at: byHand)
        XCTAssertEqual(conflict.content, .resolved(StoppedMergeFixture.resolution))
        let changes = try await repo.worktree.diffAgainstOurs(ofConflict: byHand)
        XCTAssertEqual(changes?.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text), ["ours and theirs"])
    }

    /// git leaves these conflicts without its usual markers, although nobody resolved them.
    func testConflictsWithoutTheUsualMarkersStayOpen() async throws {
        try repo.git("config", "merge.fails.driver", "false")
        let attributes = "*.lock -merge\n*.dat binary\n*.own merge=fails\n*.long conflict-marker-size=12\n"
        let paths = ["keep.lock", "binary.dat", "driver.own", "markers.long"]
        try StoppedMergeFixture.make(in: repo, conflicts: paths + ["deleted.txt", "partly.txt"], attributes: attributes)
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("deleted.txt"))
        try repo.write("partly.txt", "top\nours\n>>>>>>> feature\nbottom\n")
        try await assert(open: Set(paths + ["deleted.txt", "partly.txt"]), resolved: [])
        try repo.write("markers.long", StoppedMergeFixture.resolution)
        try await assert(open: Set(paths + ["deleted.txt", "partly.txt"]).subtracting(["markers.long"]), resolved: ["markers.long"])
    }

    /// `-diff`, common for lock files, only hides a file's diff: git still merges it as text.
    func testAFileWithoutDiffIsStillText() async throws {
        try StoppedMergeFixture.make(in: repo, conflicts: ["package.lock"], attributes: "*.lock -diff\n")
        let binary = try await repo.worktree.binaryConflictPaths(among: ["package.lock"])
        XCTAssertEqual(binary, [])
        try repo.write("package.lock", StoppedMergeFixture.resolution)
        try await assert(open: [], resolved: ["package.lock"])
    }

    /// Every status asks this, so a merge with hundreds of resolved files must not start git for each of them.
    func testTheNumberOfGitCallsDoesNotGrowWithTheFiles() async throws {
        let paths = (1...20).map { "file\($0).txt" }
        try StoppedMergeFixture.make(in: repo, conflicts: paths)
        for path in paths { try repo.write(path, StoppedMergeFixture.resolution) }
        let worktree = repo.worktree
        let before = await worktree.runner.commandLog.count
        let resolved = try await worktree.status().resolvedConflicts.count
        XCTAssertEqual(resolved, paths.count)
        let calls = await worktree.runner.commandLog.count - before
        XCTAssertLessThan(calls, 10)
    }

    func testBinaryVersionsAndLinksStayOpen() async throws {
        let icon = repo.url.appendingPathComponent("icon"), link = repo.url.appendingPathComponent("link")
        try repo.write("target", "text\n")
        // Only the base is binary; git merges the file as binary all the same.
        for (side, bytes) in [("base", Data([0])), ("theirs", Data("theirs\n".utf8)), ("ours", Data("ours\n".utf8))] {
            if side == "theirs" { try repo.git("switch", "-q", "-c", "feature") }
            if side == "ours" { try repo.git("switch", "-q", "main") }
            try bytes.write(to: icon)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: side == "ours" ? "target" : side)
            try repo.git("add", "-A")
            try repo.git("commit", "-q", "-m", side)
        }
        _ = try? repo.git("merge", "feature")
        try await assert(open: ["icon", "link"], resolved: [])
    }

    /// `git checkout -m` alone keeps rerere's record: its next run would put the old resolution back.
    func testRestoringMarkersOpensAReplayedConflictAgain() async throws {
        try StoppedMergeFixture.make(in: repo, conflicts: ["open.txt"], replayed: ["a.txt", "staged.txt"])
        try await repo.worktree.markConflictsResolved(["staged.txt"])
        try await repo.worktree.restoreConflictMarkers(["a.txt", "staged.txt"])
        try await assert(open: ["a.txt", "open.txt", "staged.txt"], resolved: [])

        try repo.write("a.txt", "better\n")
        try repo.git("rerere")
        try repo.git("reset", "-q", "--hard")
        _ = try? repo.git("merge", "feature")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("a.txt"), encoding: .utf8), "better\n", "rerere records the next resolution")
    }
}
