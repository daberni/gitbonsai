import Foundation
import XCTest
import GitEngine
@testable import GraphLayout

final class CommitSearchTests: XCTestCase {
    private func commit(_ id: String, subject: String, body: String = "", author: String = "Ada Lovelace", email: String = "ada@example.com") -> Commit {
        let date = Date(timeIntervalSince1970: 0)
        return Commit(id: ObjectName(id), parents: [], authorName: author, authorEmail: email, authorDate: date, committerName: author, committerEmail: email, committerDate: date, message: body.isEmpty ? subject : "\(subject)\n\n\(body)")
    }

    func testEmptyQueryIsNoSearch() {
        XCTAssertNil(CommitSearch(""))
        XCTAssertNil(CommitSearch("  \n"))
        XCTAssertEqual(CommitSearch("  fix ")?.text, "fix")
    }

    func testMatchesEveryFieldCaseInsensitively() throws {
        let sample = commit("0123abcd", subject: "Fix the Parser", body: "Handles RENAMES now.", author: "Grace Hopper", email: "grace@navy.mil")
        for query in ["parser", "PARSER", "renames", "grace hop", "NAVY.MIL"] {
            XCTAssertTrue(try XCTUnwrap(CommitSearch(query)).matches(sample), query)
        }
        XCTAssertFalse(try XCTUnwrap(CommitSearch("lexer")).matches(sample))
    }

    func testRefNamesMatch() throws {
        let sample = commit("0123abcd", subject: "Initial")
        let search = try XCTUnwrap(CommitSearch("release/2"))
        XCTAssertFalse(search.matches(sample))
        XCTAssertTrue(search.matches(sample, refNames: ["origin/Release/2.0", "v2.0"]))
    }

    func testUnicodeQueryFoldsCase() throws {
        let sample = commit("0123abcd", subject: "Füge Ünïcode hinzu 🌳", author: "Jürgen Öhler")
        XCTAssertTrue(try XCTUnwrap(CommitSearch("ÜNÏCODE")).matches(sample))
        XCTAssertTrue(try XCTUnwrap(CommitSearch("jürgen öh")).matches(sample))
        XCTAssertTrue(try XCTUnwrap(CommitSearch("🌳")).matches(sample))
        XCTAssertFalse(try XCTUnwrap(CommitSearch("über")).matches(sample))
    }

    /// Short hex words are ordinary text; only a prefix of four or more characters selects by SHA.
    func testSHAPrefixNeedsFourCharacters() throws {
        let sample = commit("deadbeef0123", subject: "Unrelated")
        XCTAssertFalse(try XCTUnwrap(CommitSearch("dea")).matches(sample))
        XCTAssertTrue(try XCTUnwrap(CommitSearch("dead")).matches(sample))
        XCTAssertTrue(try XCTUnwrap(CommitSearch("DEADBEEF")).matches(sample))
        XCTAssertFalse(try XCTUnwrap(CommitSearch("beef")).matches(sample), "only a prefix selects by SHA")
    }

    func testMatchingIndicesWithinRange() throws {
        let commits = [
            commit("a1", subject: "fix one"),
            commit("a2", subject: "feature"),
            commit("a3", subject: "Fix two"),
            commit("a4", subject: "docs", body: "also a fix"),
        ]
        let search = try XCTUnwrap(CommitSearch("fix"))
        XCTAssertEqual(search.matchingIndices(in: commits, range: 0..<4, refNames: [:]), [0, 2, 3])
        XCTAssertEqual(search.matchingIndices(in: commits, range: 1..<3, refNames: [:]), [2])
        XCTAssertEqual(search.matchingIndices(in: commits, range: 0..<4, refNames: ["a2": ["fixes"]]), [0, 1, 2, 3])
    }

    func testOccurrencesForHighlighting() throws {
        let search = try XCTUnwrap(CommitSearch("ab"))
        XCTAssertEqual(search.occurrences(in: "Ab cab ABAB"), [NSRange(location: 0, length: 2), NSRange(location: 4, length: 2), NSRange(location: 7, length: 2), NSRange(location: 9, length: 2)])
        XCTAssertEqual(try XCTUnwrap(CommitSearch("🌳")).occurrences(in: "a 🌳 b"), [NSRange(location: 2, length: 2)])
        XCTAssertEqual(search.occurrences(in: "none"), [])
    }
}
