import Foundation
import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Several files' diffs read with one git call must equal what each file reads on its own.
final class BatchedDiffTests: XCTestCase {
    func testUnstagedFilesSplitByPathLikeSingleReads() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("a.txt", "a\n")
        try fixture.write("b b.txt", "b\n")
        try fixture.write("ü.txt", "u\n")
        try fixture.git("add", "-A")
        try fixture.commit("base", file: "c.txt", contents: "c\n")
        try fixture.write("a.txt", "a2\n")
        try fixture.write("b b.txt", "b2\n")
        try fixture.write("ü.txt", "u2\n")

        let paths = ["a.txt", "b b.txt", "ü.txt", "c.txt"]
        let diffs = try await fixture.worktree.diffs(of: paths.map { ($0, nil) }, in: .unstaged)

        XCTAssertEqual(Set(diffs.keys), ["a.txt", "b b.txt", "ü.txt"], "c.txt has no changes and no entry")
        for path in ["a.txt", "b b.txt", "ü.txt"] {
            let single = try await fixture.worktree.diff(of: path, in: .unstaged)
            XCTAssertEqual(diffs[path], single, path)
        }
    }

    func testStagedRenameAndBinaryFile() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let lines = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try fixture.commit("base", file: "old.txt", contents: lines)
        try fixture.git("mv", "old.txt", "new.txt")
        try Data([0, 1, 2, 0, 255]).write(to: fixture.url.appendingPathComponent("blob.bin"))
        try fixture.git("add", "-A")

        let diffs = try await fixture.worktree.diffs(of: [("new.txt", "old.txt"), ("blob.bin", nil)], in: .staged)

        XCTAssertEqual(diffs["new.txt"]?.oldPath, "old.txt")
        XCTAssertEqual(diffs["new.txt"]?.isNew, false, "the original path keeps it a rename")
        XCTAssertEqual(diffs["blob.bin"]?.isBinary, true)
        let rename = try await fixture.worktree.diff(of: "new.txt", originalPath: "old.txt", in: .staged)
        XCTAssertEqual(diffs["new.txt"], rename)
    }

    func testUntrackedFilesReadEachOnTheirOwn() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.write("x.txt", "x\n")
        try fixture.write("y.txt", "y\n")

        let diffs = try await fixture.worktree.diffs(of: [("x.txt", nil), ("y.txt", nil)], in: .untracked)

        XCTAssertEqual(diffs["x.txt"]?.isNew, true)
        XCTAssertEqual(diffs["y.txt"]?.hunks.first?.lines.map(\.text), ["y"])
    }
}
