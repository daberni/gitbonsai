import Foundation
import GitEngine

/// A chosen file, together with the change it is shown for.
package struct FileSelection: Hashable {
    package let path: String
    package let originalPath: String?
    package let source: DiffSource

    package init(path: String, originalPath: String?, source: DiffSource) {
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

    package var name: String { (path as NSString).lastPathComponent }
    package var directory: String {
        let directory = (path as NSString).deletingLastPathComponent
        return directory.isEmpty ? "" : directory + "/"
    }
}
