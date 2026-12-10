import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

@MainActor
final class CommandFlatteningTests: XCTestCase {
    private func commands() -> [Command] {
        var choose = Command(id: "open.editor.choose", title: .verbatim("Open in editor with…"), keywords: ["code", "ide", "Visual Studio Code", "Zed"], glyph: .symbol("x"), action: .choose(placeholder: .verbatim("Search editors")) { [] })
        choose.direct = [
            Command(id: "open.editor.choose.vscode", title: .verbatim("Open in editor — Visual Studio Code"), keywords: ["code", "ide", "Visual Studio Code"], glyph: .symbol("x"), action: .run {}),
            Command(id: "open.editor.choose.zed", title: .verbatim("Open in editor — Zed"), keywords: ["code", "ide", "Zed"], glyph: .symbol("x"), action: .run {}),
        ]
        return [Command(id: "fetch", title: .verbatim("Fetch"), glyph: .symbol("x"), action: .run {}), choose]
    }

    private func ranked(_ query: String) -> [String] {
        let searchable = Command.searchable(commands(), query: query)
        let candidates = searchable.map { CommandRanking.Candidate(id: $0.id, title: $0.title, keywords: $0.keywords, isEnabled: $0.isEnabled) }
        return CommandRanking.rank(candidates, query: query, recent: []).map(\.id)
    }

    func testEmptySearchKeepsTheTwoStepEntry() {
        XCTAssertEqual(Command.searchable(commands(), query: " ").map(\.id), ["fetch", "open.editor.choose"])
    }

    func testSearchReplacesTheStepByOneEntryPerApp() {
        XCTAssertEqual(Command.searchable(commands(), query: "o").map(\.id), ["fetch", "open.editor.choose.vscode", "open.editor.choose.zed"])
    }

    func testEditorNameFindsTheCombination() {
        XCTAssertEqual(ranked("vs code").first, "open.editor.choose.vscode")
        XCTAssertEqual(ranked("zed"), ["open.editor.choose.zed"])
    }

    func testDisabledStepStaysOneEntry() {
        var list = commands()
        list[1].disabledReason = "No editor found"
        XCTAssertEqual(Command.searchable(list, query: "code").map(\.id), ["fetch", "open.editor.choose"])
    }
}
