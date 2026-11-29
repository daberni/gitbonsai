import Foundation
import GitEngine

extension RepositoryViewModel {
    /// Every write of the tab runs through here, queued behind the tab's other writes in `writes`.
    /// With `undo`, the status line offers to undo the write when it moved HEAD or a ref of that scope; `operation` is the git command it names.
    func write<T>(undo scope: UndoScope? = nil, operation: String, _ body: () async throws -> T) async throws -> T {
        try await writes.run(operation: operation) {
            guard let scope else { return try await body() }
            let point = await worktree.undoPoint(watching: scope.refs, reset: scope.reset)
            let result = try await body()
            if let finished = await worktree.finishUndoPoint(point) { undoOffer = UndoOffer(step: .refs(finished), operation: operation) }
            return result
        }
    }
}
