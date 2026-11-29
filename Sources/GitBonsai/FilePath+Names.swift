import Foundation
import System

extension FilePath {
    /// The last component as the app names a folder or file, such as a worktree's folder name; the whole path for the root.
    var name: String { lastComponent?.string ?? string }

    /// The path as the user types and reads it, with the home folder as `~`.
    var abbreviated: String { (string as NSString).abbreviatingWithTildeInPath }

    /// A path the user typed, with `~` standing for the home folder.
    init(expandingTilde typed: String) {
        self.init((typed as NSString).expandingTildeInPath)
    }

    /// The sibling named after this path's last component and `suffix`, as a new worktree is placed next to the main one: `/code/garden` and `feature/leaves` give `/code/garden-feature-leaves`.
    func suffixed(_ suffix: String) -> FilePath {
        removingLastComponent().appending("\(name)-\(suffix.replacingOccurrences(of: "/", with: "-"))")
    }
}
