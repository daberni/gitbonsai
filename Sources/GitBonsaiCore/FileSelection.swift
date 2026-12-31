import Foundation
import GitEngine
import System

/// A chosen file, together with the change it is shown for.
package struct FileSelection: Hashable {
    package let path: String
    package let originalPath: String?
    package let source: DiffSource

    package init(path: String, originalPath: String? = nil, source: DiffSource) {
        self.path = path
        self.originalPath = originalPath
        self.source = source
    }

    /// Working directory files can be staged or unstaged; commit files only be looked at.
    package var isStageable: Bool {
        switch source {
        case .unstaged, .untracked: true
        default: false
        }
    }

    package var isUnstageable: Bool { source == .staged }

    /// The version the diff's new side shows, for blame; nil where git has none to blame.
    var blameTarget: BlameTarget? {
        switch source {
        case .commit(let commit, _): .commit(commit.id)
        case .revisions(_, let target): .commit(target)
        case .unstaged, .workingTree: .workingTree
        // The index has no blame of its own: the history shows staged and unstaged changes together.
        case .staged, .untracked, .added: nil
        }
    }

    package var name: String { FilePath(path).name }
    package var directory: String {
        let directory = FilePath(path).removingLastComponent().string
        return directory.isEmpty ? "" : directory + "/"
    }
}
