import GitBonsaiTestSupport
import Foundation
import XCTest
@testable import GitEngine

final class LogTests: XCTestCase {
    func testLinearHistoryWithUnicodeSubjectAndMultilineBody() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let first = try fixture.commit("Initial")
        try fixture.write("file.txt", "second\n")
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", "Füge Ünïcode hinzu 🌳", "-m", "First paragraph.\n\nSecond paragraph after a blank line.\nThird line.")
        let second = try fixture.objectName("HEAD")

        let commits = try await fixture.worktree.collectLog()

        XCTAssertEqual(commits.map(\.id), [second, first])
        XCTAssertEqual(commits[0].subject, "Füge Ünïcode hinzu 🌳")
        XCTAssertEqual(commits[0].body, "First paragraph.\n\nSecond paragraph after a blank line.\nThird line.")
        XCTAssertEqual(commits[0].parents, [first])
        XCTAssertEqual(commits[1].parents, [])
        XCTAssertEqual(commits[1].body, "")
        XCTAssertEqual(commits[0].authorName, "Fixture")
        XCTAssertEqual(commits[0].authorEmail, "fixture@example.com")
        XCTAssertEqual(commits[0].authorDate, Date(timeIntervalSince1970: 1704110400))
    }

    /// The subject and body come from the whole message; they must read as git's own `%s` and `%b`, also for a subject that wraps and a separator line of spaces.
    func testSubjectAndBodyFromTheMessageMatchGit() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("file.txt", "x\n")
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "--cleanup=verbatim", "-m", "Subject that\nwraps over two lines\n   \n    indented body\nmore\n\nTrailer: value")

        let log = try await fixture.worktree.collectLog()
        let commit = try XCTUnwrap(log.first)

        XCTAssertEqual(commit.message, "Subject that\nwraps over two lines\n   \n    indented body\nmore\n\nTrailer: value")
        XCTAssertEqual(commit.subject, try fixture.git("log", "-1", "--format=%s"))
        XCTAssertEqual(commit.body, try fixture.git("log", "-1", "--format=%b"))
    }

    /// Tools on Windows end the lines of a message with CR LF.
    func testAMessageWithWindowsLineEndsHasASubjectAndABody() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.git("commit", "-q", "--allow-empty", "--cleanup=verbatim", "-m", "Subject\r\n\r\nfirst\r\nsecond\r\n")

        let log = try await fixture.worktree.collectLog()
        let commit = try XCTUnwrap(log.first)
        XCTAssertEqual(commit.subject, "Subject")
        XCTAssertEqual(commit.body, "first\nsecond")
        let last = await fixture.worktree.lastCommit()
        XCTAssertEqual(last?.message, commit.message)
    }

    func testMergeAndOctopusParents() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base")
        try fixture.git("checkout", "-q", "-b", "a")
        let a = try fixture.commit("a", file: "a.txt")
        try fixture.git("checkout", "-q", "main")
        try fixture.git("checkout", "-q", "-b", "b")
        let b = try fixture.commit("b", file: "b.txt")
        try fixture.git("checkout", "-q", "main")
        try fixture.git("checkout", "-q", "-b", "c")
        let c = try fixture.commit("c", file: "c.txt")
        try fixture.git("checkout", "-q", "main")
        try fixture.git("merge", "-q", "--no-ff", "-m", "merge a", "a")
        let merge = try fixture.objectName("HEAD")
        try fixture.git("merge", "-q", "--no-ff", "-m", "octopus", "b", "c")
        let octopus = try fixture.objectName("HEAD")

        let commits = try await fixture.worktree.collectLog()
        let byID = Dictionary(uniqueKeysWithValues: commits.map { ($0.id, $0) })

        XCTAssertEqual(commits.first?.id, octopus)
        XCTAssertEqual(byID[merge]?.parents, [base, a])
        XCTAssertEqual(byID[octopus]?.parents, [merge, b, c])
        XCTAssertTrue(byID[octopus]?.isMerge ?? false)
        XCTAssertEqual(commits.count, 6)
        // Topological order: every parent appears after its child.
        let position = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.id, $0) })
        for commit in commits {
            for parent in commit.parents {
                XCTAssertGreaterThan(position[parent]!, position[commit.id]!)
            }
        }
    }

    func testOnlyBranchesTagsAndOwnHeadMakeTheHistory() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("Base")
        let worktree = fixture.url.deletingLastPathComponent().appendingPathComponent("gitbonsai-wt-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: worktree) }
        try fixture.git("worktree", "add", "-q", "--detach", worktree)
        try fixture.git("-C", worktree, "commit", "-q", "--allow-empty", "-m", "Only in the worktree")
        let detached = ObjectName(try fixture.git("-C", worktree, "rev-parse", "HEAD"))
        try fixture.git("commit", "-q", "--allow-empty", "-m", "Tool snapshot")
        try fixture.git("update-ref", "refs/codex/snapshots/one", "HEAD")
        try fixture.git("reset", "-q", "--hard", base)

        let commits = try await fixture.worktree.collectLog()
        XCTAssertEqual(commits.map(\.id), [base])

        // From inside that worktree its own HEAD belongs to the history.
        let fromWorktree = try await Worktree(opening: worktree).collectLog()
        XCTAssertEqual(fromWorktree.map(\.id), [detached, base])
    }

    func testEmptyRepositoryYieldsNoCommits() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }

        let commits = try await fixture.worktree.collectLog()

        XCTAssertEqual(commits, [])
    }

    func testChunkedFeedingProducesIdenticalCommits() throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("Initial")
        try fixture.git("commit", "-q", "--allow-empty", "-m", "Zweiter Commit", "-m", "Body with\n\nblank lines and ünïcode")
        try fixture.git("commit", "-q", "--allow-empty", "-m", "Third")
        let raw = try runRaw(["log", "--all", LogFormat.formatArgument], in: fixture)

        let expected = LogParser.parse(raw)
        XCTAssertEqual(expected.count, 3)
        XCTAssertEqual(expected[1].body, "Body with\n\nblank lines and ünïcode")

        for chunkSize in [1, 7, 64] {
            var parser = LogParser()
            var commits: [Commit] = []
            var offset = 0
            while offset < raw.count {
                let end = min(offset + chunkSize, raw.count)
                commits += parser.feed(raw.subdata(in: offset..<end))
                offset = end
            }
            XCTAssertEqual(commits, expected, "chunk size \(chunkSize)")
        }
    }

    func testMessageWithControlBytesKeepsEveryCommit() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("Initial")
        let message = "Separators \u{1e} and \u{1f} inside"
        try fixture.git("commit", "-q", "--allow-empty", "--cleanup=verbatim", "-m", message)
        try fixture.git("tag", "-a", "-m", message, "marked")
        try fixture.git("commit", "-q", "--allow-empty", "-m", "Last")

        let commits = try await fixture.worktree.collectLog(LogOptions())
        XCTAssertEqual(commits.map(\.subject), ["Last", message, "Initial"])
        let tag = try await fixture.worktree.repository.refListing().tags.first { $0.ref.shortName == "marked" }
        XCTAssertEqual(tag?.subject, message)
    }

    private func runRaw(_ arguments: [String], in fixture: FixtureRepo) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: GitRunner.defaultGitPath().string)
        process.arguments = arguments
        process.currentDirectoryURL = fixture.url
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
}

final class WorktreeHeadLogTests: XCTestCase {
    /// A commit made on another worktree's detached HEAD is named by no ref; the history reaches it only through that HEAD.
    func testLogReachesDetachedHeadOfAnotherWorktree() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base")
        let linkedPath = fixture.url.appendingPathComponent("wt-detached").path
        try fixture.git("worktree", "add", "-q", "--detach", linkedPath, base)
        let linked = FixtureRepo(existing: URL(fileURLWithPath: linkedPath))
        try linked.git("commit", "-q", "--allow-empty", "-m", "only on the detached worktree")
        let detachedCommit = try linked.objectName("HEAD")

        let without = try await fixture.worktree.collectLog()
        XCTAssertFalse(without.contains { $0.id == detachedCommit })

        var options = LogOptions()
        options.worktreeHeads = LogOptions.detachedHeads(of: try await fixture.worktree.repository.worktrees())
        XCTAssertEqual(options.worktreeHeads, [detachedCommit])
        let with = try await fixture.worktree.collectLog(options)
        XCTAssertEqual(with.map(\.subject), ["only on the detached worktree", "base"])
        let order = try await fixture.worktree.historyOrder(.date, stashCommits: [], worktreeHeads: options.worktreeHeads)
        XCTAssertEqual(order, with.map(\.id))
    }
}
