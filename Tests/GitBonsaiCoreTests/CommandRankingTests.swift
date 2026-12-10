import Foundation
import XCTest
import GitEngine
@testable import GitBonsaiCore

final class CommandRankingTests: XCTestCase {
    private func ids(_ results: [CommandRanking.Result]) -> [String] { results.map(\.id) }

    func testFuzzyMatchNeedsCharactersInOrderAndIgnoresCaseAndUmlauts() throws {
        XCTAssertNotNil(FuzzyMatch.match("pll", in: "Pull"))
        XCTAssertNil(FuzzyMatch.match("llp", in: "Pull"))
        XCTAssertNotNil(FuzzyMatch.match("OFFNEN", in: "Im Terminal öffnen"))
        XCTAssertEqual(FuzzyMatch.match("", in: "Pull"), FuzzyMatch(score: 0, ranges: []))
    }

    func testRangesPreferWordStartsAndAreMergedUTF16Ranges() throws {
        let text = "Im Terminal öffnen"
        let match = try XCTUnwrap(FuzzyMatch.match("te", in: text))
        // "te" exists inside "Terminal" right at its word start, not in "öffnen".
        XCTAssertEqual(match.ranges, [NSRange(location: 3, length: 2)])
        let initials = try XCTUnwrap(FuzzyMatch.match("ito", in: text))
        XCTAssertEqual(initials.ranges.map { (text as NSString).substring(with: $0) }, ["I", "T", "ö"])
    }

    func testEveryCharacterBeforeAnEmojiCountsInUTF16() throws {
        let text = "🌳 Pull"
        let match = try XCTUnwrap(FuzzyMatch.match("pull", in: text))
        XCTAssertEqual(match.ranges, [NSRange(location: 3, length: 4)])
    }

    func testPrefixAndWordStartsBeatScatteredHits() throws {
        let candidates = [
            CommandRanking.Candidate(id: "stash-apply", title: "Stash apply popular"),
            CommandRanking.Candidate(id: "pull", title: "Pull"),
            CommandRanking.Candidate(id: "push", title: "Push"),
        ]
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "pu", recent: [])), ["pull", "push", "stash-apply"])
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "pul", recent: [])), ["pull", "stash-apply"])
    }

    /// The command bar passes each entry's context (repository, remote or app name) as a keyword, so a subtitle is searchable, while a title match of the same word still comes first.
    func testSubtitlesMatchBelowTitles() throws {
        let candidates = [
            CommandRanking.Candidate(id: "editor", title: "Open in Editor", keywords: ["tour-android · Visual Studio Code"]),
            CommandRanking.Candidate(id: "terminal", title: "Open in Terminal", keywords: ["tour-android · Ghostty"]),
            CommandRanking.Candidate(id: "fetch", title: "Fetch origin", keywords: ["origin"]),
            CommandRanking.Candidate(id: "code", title: "Copy Code Path"),
        ]
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "ghostty", recent: [])), ["terminal"])
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "code", recent: [])), ["code", "editor"])
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "tour", recent: [])), ["editor", "terminal"])
    }

    func testKeywordsMatchWithoutHighlightingTheTitle() throws {
        let candidates = [CommandRanking.Candidate(id: "terminal", title: "Im Terminal öffnen", keywords: ["shell", "iTerm"])]
        let result = try XCTUnwrap(CommandRanking.rank(candidates, query: "shell", recent: []).first)
        XCTAssertEqual(result.id, "terminal")
        XCTAssertEqual(result.titleRanges, [])
    }

    func testATitleWordBeatsTheSameWordAsKeyword() throws {
        let candidates = [
            CommandRanking.Candidate(id: "settings", title: "Einstellungen …", keywords: ["editor", "terminal"]),
            CommandRanking.Candidate(id: "editor", title: "Im Editor öffnen"),
        ]
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "editor", recent: [])), ["editor", "settings"])
    }

    func testEveryQueryWordMustMatchInAnyOrder() throws {
        let candidates = [
            CommandRanking.Candidate(id: "tags", title: "Tags pushen"),
            CommandRanking.Candidate(id: "push", title: "Push"),
        ]
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "push tags", recent: [])), ["tags"])
    }

    func testRecentlyUsedCommandsComeFirstInRecencyOrder() throws {
        let candidates = ["fetch", "pull", "push", "stash"].map { CommandRanking.Candidate(id: $0, title: $0.capitalized) }
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "", recent: ["stash", "pull"])), ["stash", "pull", "fetch", "push"])
        // With a query, a recent match leads even when another one matches better.
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "p", recent: ["push"])), ["push", "pull"])
    }

    func testDisabledCommandsStayListedBehindEnabledOnes() throws {
        let candidates = [
            CommandRanking.Candidate(id: "pull", title: "Pull", isEnabled: false),
            CommandRanking.Candidate(id: "push", title: "Push"),
        ]
        XCTAssertEqual(ids(CommandRanking.rank(candidates, query: "pu", recent: ["pull"])), ["push", "pull"])
    }
}
