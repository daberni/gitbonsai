import Foundation

/// Where discarded untracked files go. macOS picks the folder of the user's Trash itself, so tests pass one of their own.
package struct Trash: Sendable {
    let move: @Sendable (URL) throws -> Void

    package init(move: @escaping @Sendable (URL) throws -> Void) {
        self.move = move
    }

    package static let user = Trash { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
}
