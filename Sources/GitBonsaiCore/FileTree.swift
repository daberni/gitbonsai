import Foundation

/// The files of one file list section as folders: subfolders first, then the files, each by name; a folder whose only content is one other folder shares its row ("Sources/GitBonsai"), as in most clients.
/// Built in one pass over the paths; the file list's outline view collapses and indents the folders.
package struct FileTree: Equatable {
    package struct Folder: Equatable {
        /// The whole path with a trailing slash, unique within the tree: the key of its collapsed state.
        package let path: String
        /// Relative to the parent folder; several names when single folders were joined.
        package let name: String
        package let depth: Int
        /// The folder's files, nested ones included, as positions in `order`.
        package let files: Range<Int>
    }

    package enum Node: Equatable {
        /// An index into `folders`.
        case folder(Int)
        /// A position in `order`, and the folder depth the file sits at.
        case file(Int, depth: Int)
    }

    /// Indexes into the paths the tree was built from, in tree order.
    package private(set) var order: [Int] = []
    package private(set) var folders: [Folder] = []
    /// Every folder and file, each folder before its contents.
    package private(set) var nodes: [Node] = []

    private final class Trie {
        var folders: [String: Trie] = [:]
        var files: [Int] = []
    }

    package init(paths: [String]) {
        let root = Trie()
        for (index, path) in paths.enumerated() {
            var node = root
            let components = path.split(separator: "/", omittingEmptySubsequences: true)
            for component in components.dropLast() {
                let name = String(component)
                if let next = node.folders[name] {
                    node = next
                } else {
                    let next = Trie()
                    node.folders[name] = next
                    node = next
                }
            }
            node.files.append(index)
        }
        emit(root, path: "", depth: 0, paths: paths)
    }

    private mutating func emit(_ trie: Trie, path: String, depth: Int, paths: [String]) {
        for name in trie.folders.keys.sorted() {
            var folder = trie.folders[name]!
            var joined = name
            while folder.files.isEmpty, folder.folders.count == 1, let (child, next) = folder.folders.first {
                joined += "/" + child
                folder = next
            }
            let index = folders.count
            let start = order.count
            folders.append(Folder(path: path + joined + "/", name: joined, depth: depth, files: start..<start))
            nodes.append(.folder(index))
            emit(folder, path: path + joined + "/", depth: depth + 1, paths: paths)
            let finished = folders[index]
            folders[index] = Folder(path: finished.path, name: finished.name, depth: depth, files: start..<order.count)
        }
        for file in trie.files {
            nodes.append(.file(order.count, depth: depth))
            order.append(file)
        }
    }

    package func depth(of node: Node) -> Int {
        switch node {
        case .folder(let index): folders[index].depth
        case .file(_, let depth): depth
        }
    }
}
