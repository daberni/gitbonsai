import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

extension FixtureRepo {
    /// Sets every user setting known to change the output of the commands the engine parses, as a user's global configuration might.
    func configureHostile() throws {
        let external = url.appendingPathComponent(".git/external-diff.sh")
        try "#!/bin/sh\necho EXTERNAL DIFF\n".write(to: external, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: external.path)
        let settings: [(String, String)] = [
            ("core.quotepath", "true"),
            ("color.ui", "always"),
            ("color.diff", "always"),
            ("color.status", "always"),
            ("color.branch", "always"),
            ("diff.noprefix", "true"),
            ("diff.mnemonicPrefix", "true"),
            ("diff.relative", "true"),
            ("diff.external", external.path),
            ("diff.context", "0"),
            ("diff.renames", "false"),
            ("diff.submodule", "log"),
            ("diff.suppressBlankEmpty", "true"),
            ("log.decorate", "full"),
            ("log.abbrevCommit", "true"),
            ("log.follow", "true"),
            ("log.showSignature", "true"),
            ("format.pretty", "oneline"),
            ("i18n.logOutputEncoding", "ISO-8859-1"),
            ("status.showUntrackedFiles", "no"),
        ]
        for (key, value) in settings { try git("config", key, value) }
    }
}

/// The parsers read the same output whatever the user configured.
final class HostileConfigTests: XCTestCase {
    private func numbered(changing changes: [Int: String] = [:]) -> String {
        (1...20).map { changes[$0] ?? ($0 == 10 ? "" : "line \($0)") }.joined(separator: "\n") + "\n"
    }

    func testDiffKeepsContextPrefixesAndBlankLines() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        try fixture.commit("base", file: "numbers.txt", contents: numbered())
        try fixture.write("numbers.txt", numbered(changing: [8: "line eight", 18: "line eighteen"]))

        let diff = try XCTUnwrapAsync(await fixture.worktree.diff(of: "numbers.txt", in: .unstaged))

        XCTAssertEqual(diff.path, "numbers.txt")
        XCTAssertEqual(diff.hunks.count, 2)
        let first = diff.hunks[0]
        XCTAssertEqual(first.lines.count, 8, "three context lines on each side, as git's default")
        let blank = try XCTUnwrap(first.lines.first { $0.oldNumber == 10 })
        XCTAssertEqual(blank.kind, .context)
        XCTAssertEqual(blank.text, "")
        XCTAssertEqual(diff.stat, DiffStat(added: 2, removed: 2))
        let stats = try await fixture.worktree.workingStats(staged: false)
        XCTAssertEqual(stats["numbers.txt"], DiffStat(added: 2, removed: 2))
    }

    func testChangedFilesDetectRenamesAndKeepUnicodePaths() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        try fixture.commit("base", file: "alt.txt", contents: numbered())
        try fixture.git("mv", "alt.txt", "neu ü.txt")
        let id = try fixture.commit("rename", file: "other.txt", contents: "x\n")
        let commit = try XCTUnwrapAsync(try await fixture.worktree.collectLog().first)
        XCTAssertEqual(commit.id, id)

        let files = try await fixture.worktree.repository.changedFiles(of: commit)

        let renamed = try XCTUnwrap(files.first { $0.path == "neu ü.txt" })
        XCTAssertEqual(renamed.state, .renamed)
        XCTAssertEqual(renamed.originalPath, "alt.txt")
        XCTAssertEqual(files.first { $0.path == "other.txt" }?.stat, DiffStat(added: 1, removed: 0))
    }

    func testLogReadsMessagesAsUTF8() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        let id = try fixture.commit("Grüße aus Wien")

        let commits = try await fixture.worktree.collectLog()

        XCTAssertEqual(commits.map(\.id), [id])
        XCTAssertEqual(commits[0].subject, "Grüße aus Wien")
    }

    func testStatusListsUntrackedFiles() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        try fixture.commit("base")
        try fixture.write("neu ü.txt", "x\n")

        let status = try await fixture.worktree.status()

        XCTAssertEqual(status.entries.map(\.path), ["neu ü.txt"])
    }

    func testRevertingChangesAppliesItsOwnPatch() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        try fixture.commit("base", file: "numbers.txt", contents: numbered())
        try fixture.commit("change", file: "numbers.txt", contents: numbered(changing: [2: "line two"]))
        let commit = try XCTUnwrapAsync(try await fixture.worktree.collectLog().first)

        try await fixture.worktree.revertChanges(of: commit, paths: ["numbers.txt"])

        XCTAssertEqual(try String(contentsOf: fixture.url.appendingPathComponent("numbers.txt"), encoding: .utf8), numbered())
    }
}
