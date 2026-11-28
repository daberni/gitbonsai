import XCTest
import GitEngine
@testable import GitBonsai

/// Moving to parents and children, and when the commands are disabled.
final class CommitRelativesTests: XCTestCase {
    private func commit(_ id: String, _ parents: [String]) -> Commit {
        let date = Date(timeIntervalSince1970: 0)
        return Commit(id: ObjectName(id), parents: parents.map { ObjectName($0) }, authorName: "", authorEmail: "", authorDate: date, committerName: "", committerEmail: "", committerDate: date, subject: id, body: "", trailers: [])
    }

    func testOctopusParentsMarkTheFirst() {
        let parents = CommitRelatives.parents(of: commit("m", ["a", "b", "c"]))
        XCTAssertEqual(parents.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(parents.map(\.isFirstParent), [true, false, false])
    }

    func testChildrenAreTheLoadedCommitsNamingItInHistoryOrder() {
        let history = [commit("m", ["x", "base"]), commit("x", ["base"]), commit("y", ["base"]), commit("base", [])]
        let children = CommitRelatives.children(of: "base", in: history)
        XCTAssertEqual(children.map(\.id), ["m", "x", "y"])
        XCTAssertEqual(children.map(\.isFirstParent), [false, true, true])
        XCTAssertEqual(CommitRelatives.children(of: "m", in: history), [])
    }
}
