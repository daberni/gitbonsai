import GitBonsaiTestSupport
import System
import XCTest
@testable import GitEngine

/// Reading objects through one running `git cat-file --batch-command`, against real repositories.
final class ObjectReaderTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo()
    }

    override func tearDown() {
        fixture.remove()
    }

    private func write(_ data: Data, to name: String) throws {
        try data.write(to: fixture.url.appendingPathComponent(name))
    }

    private func commitAll() throws {
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", "files")
    }

    private func text(_ name: Revision, from reader: ObjectReader) async throws -> String {
        String(decoding: try await reader.blob(name), as: UTF8.self)
    }

    /// Waits until no process has this ID any more, so that a zombie or a leaked git fails.
    private func waitUntilGone(_ processID: pid_t) async throws {
        try await waitUntil { kill(processID, 0) == -1 && errno == ESRCH }
    }

    /// A git in front of the real one: `script` runs first, with the arguments in `$@` and `$dir` for a folder of its own.
    private func wrapper(_ script: String) throws -> FilePath {
        let folder = fixture.url.appendingPathComponent(".git/wrapper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("git").path
        try "#!/bin/sh\ndir='\(folder.path)'\n\(script)\nexec '\(TestGitEnvironment.gitPath)' \"$@\"\n".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        return FilePath(file)
    }

    private func reader(git: FilePath = TestGitEnvironment.gitPath) -> ObjectReader {
        ObjectReader(runner: GitRunner(repositoryPath: FilePath(fixture.path), gitPath: git))
    }

    // MARK: Answers

    func testReadsEveryKindOfEntryThroughOneProcess() async throws {
        let binary = Data([0, 10, 13, 255, 0, 10] + Array(repeating: 10, count: 100_000))
        try write(binary, to: "data.bin")
        try write(Data(), to: "empty")
        try write(Data("umlaut\n".utf8), to: "Grüße 🌳 missing.txt")
        try write(Data("newline\n".utf8), to: "two\nlines.txt")
        try fixture.git("add", "-A")
        try fixture.git("update-index", "--add", "--cacheinfo", "160000,1111111111111111111111111111111111111111,module")
        try fixture.git("commit", "-q", "-m", "files")
        let reader = reader()

        let read = try await reader.blob("HEAD:data.bin")
        XCTAssertEqual(read, binary)
        let first = await reader.processID
        let empty = try await reader.blob("HEAD:empty")
        XCTAssertEqual(empty, Data())
        let emptySize = try await reader.size(of: "HEAD:empty")
        XCTAssertEqual(emptySize, 0)
        // As git lists the path: Foundation may write the umlaut decomposed.
        let unicodePath = try XCTUnwrap(try fixture.git("ls-tree", "-z", "--name-only", "HEAD").split(separator: "\0").first { $0.hasSuffix("missing.txt") })
        let unicode = try await text("HEAD:\(String(unicodePath))", from: reader)
        XCTAssertEqual(unicode, "umlaut\n")
        let newline = try await text("HEAD:two\nlines.txt", from: reader)
        XCTAssertEqual(newline, "newline\n")

        for absent: Revision in ["HEAD:module", "HEAD:nowhere", "HEAD:no\nwhere", "nowhere:data.bin", "2222222222222222222222222222222222222222"] {
            let size = try await reader.size(of: absent)
            XCTAssertNil(size, "\(absent)")
            do {
                _ = try await reader.blob(absent)
                XCTFail("\(absent) has no content")
            } catch let error as GitError {
                XCTAssertEqual(error.exitCode, 128)
            }
        }
        do {
            _ = try await reader.blob("HEAD:")
            XCTFail("a tree is no blob")
        } catch is GitError {}

        let after = try await reader.blob("HEAD:data.bin")
        XCTAssertEqual(after, binary)
        let last = await reader.processID
        XCTAssertNotNil(first)
        XCTAssertEqual(first, last, "no answer cost the process")
    }

    /// git before 2.42 has no `-Z`: a path with a newline is read by a git of its own.
    func testNewlinePathsGetTheirOwnProcessBeforeGit242() async throws {
        try write(Data("newline\n".utf8), to: "two\nlines.txt")
        try write(Data("plain\n".utf8), to: "plain.txt")
        try commitAll()
        let old = try wrapper("""
        echo "$@" >> "$dir/calls"
        case "$*" in *--version) echo 'git version 2.41.0'; exit;; *-Z*) echo 'unknown switch Z' >&2; exit 129;; esac
        """)
        let reader = reader(git: old)

        let plain = try await text("HEAD:plain.txt", from: reader)
        XCTAssertEqual(plain, "plain\n")
        let size = try await reader.size(of: "HEAD:two\nlines.txt")
        XCTAssertEqual(size, 8)
        let newline = try await text("HEAD:two\nlines.txt", from: reader)
        XCTAssertEqual(newline, "newline\n")
        let absent = try await reader.size(of: "HEAD:no\nwhere")
        XCTAssertNil(absent)
        let missing = try await reader.size(of: "HEAD:no where")
        XCTAssertNil(missing)

        let calls = try String(contentsOfFile: old.removingLastComponent().appending("calls").string, encoding: .utf8)
        XCTAssertEqual(calls.components(separatedBy: "cat-file --batch-command -z\n").count, 2, calls)
        XCTAssertTrue(calls.contains("cat-file blob HEAD:two\nlines.txt"), calls)
    }

    func testConcurrentRequestsGetTheirOwnAnswers() async throws {
        for index in 0..<40 { try write(Data(repeating: UInt8(index), count: index * 5_000), to: "f\(index)") }
        try commitAll()
        let reader = reader()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    let content = try await reader.blob("HEAD:f\(index % 40)")
                    XCTAssertEqual(content, Data(repeating: UInt8(index % 40), count: index % 40 * 5_000))
                }
            }
            try await group.waitForAll()
        }
    }

    /// The limit is checked on the size alone: the content is never asked for.
    func testABlobOverTheLimitIsNotRead() async throws {
        let base = String(repeating: "line\n", count: (Worktree.conflictTextLimit / 5) + 10)
        try fixture.commit("base", file: "big.txt", contents: base)
        try fixture.git("switch", "-q", "-c", "side")
        try fixture.commit("side", file: "big.txt", contents: "side\n" + base)
        try fixture.git("switch", "-q", "main")
        try fixture.commit("main", file: "big.txt", contents: "main\n" + base)
        _ = try? fixture.git("merge", "side")
        let worktree = fixture.worktree
        let conflict = try await worktree.conflict(at: "big.txt")
        guard case .binary = conflict.content else { return XCTFail("\(conflict.content)") }
        let requests = await worktree.runner.commandLog.map(\.result.arguments).filter { $0.first == "cat-file" }
        XCTAssertTrue(requests.contains { $0.contains("info") })
        XCTAssertFalse(requests.contains { $0.contains("contents") || $0.contains("blob") }, "\(requests)")
    }

    // MARK: What changes while git runs

    func testIndexEntriesAreNeverStale() async throws {
        try fixture.commit("one", file: "a.txt", contents: "one\n")
        let reader = reader()
        for step in 0..<10 {
            // The same length each time, and faster than a second: only the replaced index file tells.
            let content = "step \(step)\n"
            try fixture.write("a.txt", content)
            try fixture.git("add", "a.txt")
            let staged = try await text(":a.txt", from: reader)
            XCTAssertEqual(staged, content)
            let stage = try await text(":0:a.txt", from: reader)
            XCTAssertEqual(stage, content)
        }
        let before = await reader.processID
        _ = try await reader.size(of: ":a.txt")
        let unchanged = await reader.processID
        XCTAssertEqual(before, unchanged, "an unchanged index keeps the process")

        try fixture.git("rm", "-q", "--cached", "a.txt")
        let removed = try await reader.size(of: ":a.txt")
        XCTAssertNil(removed)
    }

    func testStagesFollowAConflictAndItsResolution() async throws {
        try fixture.commit("base", file: "a.txt", contents: "base\n")
        try fixture.git("switch", "-q", "-c", "side")
        try fixture.commit("side", file: "a.txt", contents: "side\n")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("main", file: "a.txt", contents: "main\n")
        let reader = reader()
        let before = try await reader.size(of: ":2:a.txt")
        XCTAssertNil(before)
        _ = try? fixture.git("merge", "side")
        let sides = [try await text(":1:a.txt", from: reader), try await text(":2:a.txt", from: reader), try await text(":3:a.txt", from: reader)]
        XCTAssertEqual(sides, ["base\n", "main\n", "side\n"])
        try fixture.git("add", "a.txt")
        let after = try await reader.size(of: ":2:a.txt")
        XCTAssertNil(after)
    }

    func testNewCommitsAndRepackedObjectsAreFoundByTheSameProcess() async throws {
        try fixture.commit("one", file: "a.txt", contents: "one\n")
        let reader = reader()
        let one = try await text("HEAD:a.txt", from: reader)
        XCTAssertEqual(one, "one\n")
        let first = await reader.processID
        try fixture.commit("two", file: "a.txt", contents: "two\n")
        let two = try await text("HEAD:a.txt", from: reader)
        XCTAssertEqual(two, "two\n")
        try fixture.git("gc", "-q", "--prune=now")
        let packed = try await text("HEAD~1:a.txt", from: reader)
        XCTAssertEqual(packed, "one\n")
        let last = await reader.processID
        XCTAssertEqual(first, last)
    }

    func testEachWorktreeReadsItsOwnHeadAndIndex() async throws {
        try fixture.commit("one", file: "a.txt", contents: "main\n")
        let linked = fixture.url.appendingPathComponent(".git/linked")
        try fixture.git("worktree", "add", "-q", "-b", "other", linked.path)
        let other = FixtureRepo(existing: linked)
        try other.commit("other", file: "a.txt", contents: "other\n")
        try other.write("a.txt", "staged\n")
        try other.git("add", "a.txt")
        let repository = fixture.worktree.repository
        let main = repository.objectReader(for: FilePath(fixture.path)), side = repository.objectReader(for: FilePath(linked.path))
        let read = [try await text("HEAD:a.txt", from: main), try await text(":a.txt", from: main), try await text("HEAD:a.txt", from: side), try await text(":a.txt", from: side)]
        XCTAssertEqual(read, ["main\n", "main\n", "other\n", "staged\n"])
    }

    func testAFolderReplacedByAnotherRepositoryIsReadAnew() async throws {
        try fixture.commit("one", file: "a.txt", contents: "old\n")
        let reader = reader()
        _ = try await reader.blob("HEAD:a.txt")
        try FileManager.default.removeItem(at: fixture.url)
        do {
            _ = try await reader.blob("HEAD:a.txt")
            XCTFail("the folder is gone")
        } catch is MissingWorkingDirectory {}
        try FixtureRepo(at: fixture.url).commit("two", file: "a.txt", contents: "new\n")
        let new = try await text("HEAD:a.txt", from: reader)
        XCTAssertEqual(new, "new\n")
    }

    // MARK: The process

    func testAKilledProcessIsReplaced() async throws {
        let content = Data(repeating: 7, count: 3_000_000)
        try write(content, to: "large")
        try commitAll()
        let reader = reader()
        _ = try await reader.blob("HEAD:large")
        let first = try XCTUnwrapAsync(await reader.processID)
        kill(first, SIGKILL)
        let again = try await reader.blob("HEAD:large")
        XCTAssertEqual(again, content)
        try await waitUntilGone(first)
        let second = await reader.processID
        XCTAssertNotEqual(first, second)
    }

    /// The first git dies after half an answer; the request is asked again and gets the whole one.
    func testAProcessThatDiesInTheMiddleOfAnAnswerIsAskedAgain() async throws {
        try fixture.commit("one", file: "a.txt", contents: "content\n")
        let dying = try wrapper("""
        case "$*" in *--batch-command*) if [ ! -e "$dir/died" ]; then touch "$dir/died"; printf '45b983be36b73c0788dc9cbcb76cbb80fc7bb057 blob 8\\0con'; exit 1; fi;; esac
        """)
        let content = try await text("HEAD:a.txt", from: reader(git: dying))
        XCTAssertEqual(content, "content\n")
    }

    func testAGitThatKeepsDyingFailsTheRequest() async throws {
        try fixture.commit("one", file: "a.txt")
        let broken = try wrapper("case \"$*\" in *--batch-command*) echo 'fatal: broken' >&2; exit 128;; esac")
        do {
            _ = try await reader(git: broken).blob("HEAD:a.txt")
            XCTFail("no answer")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("fatal: broken"), error.localizedDescription)
        }
    }

    func testCancellingInTheMiddleOfAnAnswerLeavesTheNextOneWhole() async throws {
        let large = Data(repeating: 9, count: 40_000_000)
        try write(large, to: "large")
        try write(Data("small\n".utf8), to: "small")
        try commitAll()
        let reader = reader()
        for delay in [0, 2, 5, 10, 20] {
            let reading = Task { try await reader.blob("HEAD:large") }
            try await Task.sleep(for: .milliseconds(delay))
            reading.cancel()
            let small = try await text("HEAD:small", from: reader)
            XCTAssertEqual(small, "small\n")
        }
    }

    func testCancellingARequestGitDoesNotAnswerStopsIt() async throws {
        try fixture.commit("one", file: "a.txt", contents: "content\n")
        let hanging = try wrapper("""
        case "$*" in *--batch-command*) if [ ! -e "$dir/hung" ]; then touch "$dir/hung"; exec sleep 60; fi;; esac
        """)
        let reader = reader(git: hanging)
        let reading = Task { try await reader.blob("HEAD:a.txt") }
        try await waitUntil { FileManager.default.fileExists(atPath: hanging.removingLastComponent().appending("hung").string) }
        let stuck = try XCTUnwrapAsync(await reader.processID)
        reading.cancel()
        do {
            _ = try await reading.value
            XCTFail("cancelled")
        } catch is CancellationError {}
        try await waitUntilGone(stuck)
        let content = try await text("HEAD:a.txt", from: reader)
        XCTAssertEqual(content, "content\n")
    }

    func testAnIdleProcessExitsAndTheNextRequestStartsAnother() async throws {
        try fixture.commit("one", file: "a.txt", contents: "content\n")
        let reader = ObjectReader(runner: GitRunner(repositoryPath: FilePath(fixture.path)), idleTime: .milliseconds(200))
        _ = try await reader.blob("HEAD:a.txt")
        let first = try XCTUnwrapAsync(await reader.processID)
        try await waitUntilGone(first)
        let content = try await text("HEAD:a.txt", from: reader)
        XCTAssertEqual(content, "content\n")
    }

    func testClosingTheRepositoryEndsItsProcessAndALaterReadStartsAnother() async throws {
        try fixture.commit("one", file: "a.txt", contents: "content\n")
        let worktree = fixture.worktree
        _ = try await worktree.blobData(at: .object("HEAD:a.txt"))
        let running = try XCTUnwrapAsync(await worktree.objects.processID)
        worktree.repository.endObjectReaders()
        try await waitUntilGone(running)
        let content = try await text("HEAD:a.txt", from: worktree.objects)
        XCTAssertEqual(content, "content\n")
    }

    func testReleasingTheRepositoryEndsItsProcess() async throws {
        try fixture.commit("one", file: "a.txt", contents: "content\n")
        var worktree: Worktree? = fixture.worktree
        _ = try await worktree?.blobData(at: .object("HEAD:a.txt"))
        let running = try XCTUnwrapAsync(await worktree?.objects.processID)
        XCTAssertEqual(kill(running, 0), 0)
        worktree = nil
        try await waitUntilGone(running)
    }
}
