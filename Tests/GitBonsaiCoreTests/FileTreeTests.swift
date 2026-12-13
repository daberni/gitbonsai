import XCTest
@testable import GitBonsaiCore

/// The folder tree of a file list: which folders share a row and which files a folder stands for.
final class FileTreeTests: XCTestCase {
    private let paths = [
        "README.md",
        "Sources/GitBonsai/App.swift",
        "Sources/GitBonsai/Views/Row.swift",
        "Sources/GitEngine/Git.swift",
        "Tests/Fixtures/Deep/Only/case.txt",
        "docs/ünïcode/名前.md",
    ]

    func testFoldersComeFirstAndSingleFolderChainsShareARow() {
        let tree = FileTree(paths: paths)
        XCTAssertEqual(describe(tree, tree.nodes), [
            "Sources/ 0 [Row.swift, App.swift, Git.swift]",
            "GitBonsai/ 1 [Row.swift, App.swift]",
            "Views/ 2 [Row.swift]",
            "  Row.swift 3",
            "  App.swift 2",
            "GitEngine/ 1 [Git.swift]",
            "  Git.swift 2",
            "Tests/Fixtures/Deep/Only/ 0 [case.txt]",
            "  case.txt 1",
            "docs/ünïcode/ 0 [名前.md]",
            "  名前.md 1",
            "  README.md 0",
        ])
        XCTAssertEqual(tree.folders.map(\.path), ["Sources/", "Sources/GitBonsai/", "Sources/GitBonsai/Views/", "Sources/GitEngine/", "Tests/Fixtures/Deep/Only/", "docs/ünïcode/"])
        XCTAssertEqual(tree.order.count, paths.count, "every file once")
    }

    /// A folder holding files of its own keeps its row even with a single subfolder.
    func testFolderWithFilesIsNotJoined() {
        let tree = FileTree(paths: ["a/one.txt", "a/b/two.txt"])
        XCTAssertEqual(tree.folders.map(\.name), ["a", "b"])
    }

    private func describe(_ tree: FileTree, _ nodes: [FileTree.Node]) -> [String] {
        nodes.map { node in
            switch node {
            case .folder(let index):
                let folder = tree.folders[index]
                let files = folder.files.map { (paths[tree.order[$0]] as NSString).lastPathComponent }
                return "\(folder.path.split(separator: "/").suffix(folder.name.split(separator: "/").count).joined(separator: "/") + "/") \(folder.depth) [\(files.joined(separator: ", "))]"
            case .file(let position, let depth):
                return "  \((paths[tree.order[position]] as NSString).lastPathComponent) \(depth)"
            }
        }
    }
}
