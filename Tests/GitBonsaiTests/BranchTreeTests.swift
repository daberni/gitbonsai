import Foundation
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

final class BranchTreeTests: XCTestCase {
    private func names(_ entries: [BranchTree.Entry<Int>]) -> [String] {
        entries.map {
            switch $0 {
            case .folder(let name, let children): name + "[" + children.map(\.name).joined(separator: ",") + "]"
            case .branch(let name, _): name
            }
        }
    }

    /// Folders used to come first; now they sit among the plain branches where their name puts them.
    func testFoldersAndBranchesSortTogetherByName() {
        let input = ["main", "codex/b", "alpha", "bugfix/z", "bugfix/a", "develop", "Zeta", "codex/a"].enumerated().map { (name: $0.element, item: $0.offset) }
        XCTAssertEqual(names(BranchTree.entries(input)), ["alpha", "bugfix/[a,z]", "codex/[a,b]", "develop", "main", "Zeta"])
    }

    func testFolderSortsByItsNameWithoutSlash() {
        let input = [(name: "release-2", item: 0), (name: "release/1.0", item: 1), (name: "rel", item: 2)]
        XCTAssertEqual(names(BranchTree.entries(input)), ["rel", "release/[1.0]", "release-2"])
    }

    func testNumbersSortByValue() {
        let input = [(name: "v10", item: 0), (name: "v9", item: 1)]
        XCTAssertEqual(names(BranchTree.entries(input)), ["v9", "v10"])
    }
}
