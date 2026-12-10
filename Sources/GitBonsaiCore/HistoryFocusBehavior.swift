import Foundation
import GitEngine

/// Which row the history selects and scrolls to once a refresh rebuilt its rows.
package enum HistoryFocusBehavior: Equatable {
    /// The selected commit stays selected at the same place on screen, as long as it is still in the history.
    case keepSelection
    /// Nobody asked to look elsewhere, as after a fetch: like `keepSelection`, but when the selected commit left the history the view stays where it was and nothing else is selected.
    case keepPlace
    /// The action moved the working tree on purpose, such as a checkout or applying a stash: the uncommitted changes or HEAD are selected and HEAD is brought into view.
    case current
    /// The action may have moved HEAD, such as a reset, pull, rebase or undo: `current` when HEAD is on another commit afterwards, else `keepSelection`.
    case followHead
    /// The action moved HEAD away from `from`, such as a pull: a selection on that commit moves to the new HEAD, any other selection stays. `from` is read before git runs, since a refresh from the file watcher can take in the new HEAD first.
    case followSelectedHead(from: ObjectName?)
}
