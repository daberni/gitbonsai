import Foundation
import GitEngine

/// The writes of one tab, run one after another: two at once would fail on git's index lock or record each other's undo point.
/// A write started while another runs waits its turn. The same operation already waiting is not queued twice; the second ends with `CancellationError`, which is not reported.
@MainActor
final class WriteQueue {
    /// One write, named by its git command.
    final class Entry {
        let operation: String
        /// When its turn came; nil while it waits.
        fileprivate(set) var start: ContinuousClock.Instant?
        fileprivate var turn: CheckedContinuation<Void, Never>?

        fileprivate init(operation: String) {
            self.operation = operation
        }
    }

    /// The write under way, if any.
    private(set) var running: Entry? { didSet { onChange?() } }
    /// The writes waiting their turn, oldest first.
    private(set) var pending: [Entry] = []
    /// Another write runs, or none does any more.
    var onChange: (() -> Void)?

    /// Runs `body` once every write queued before it has finished.
    func run<T>(operation: String, _ body: () async throws -> T) async throws -> T {
        let entry = Entry(operation: operation)
        if running != nil {
            guard !pending.contains(where: { $0.operation == operation }) else { throw CancellationError() }
            pending.append(entry)
            // `next()` hands the turn over with `running` already set, so nothing started meanwhile overtakes this write.
            await withCheckedContinuation { entry.turn = $0 }
        } else {
            start(entry)
        }
        defer { next() }
        return try await body()
    }

    /// Runs a write of `worktree` in its turn. With `undo`, `offer` receives the undo offer once the write moved HEAD or a ref of that scope; `operation` is the git command it names. The write runs without an offer when they cannot be read before or after it.
    func run<T>(undo scope: UndoScope?, in worktree: Worktree, operation: String, offer: (UndoHistory.Offer) -> Void, _ body: () async throws -> T) async throws -> T {
        try await run(operation: operation) {
            guard let scope else { return try await body() }
            let point = try? await worktree.undoPoint(watching: scope.refs, reset: scope.reset)
            let result = try await body()
            if let point, let finished = try? await worktree.finishUndoPoint(point) { offer(UndoHistory.Offer(step: .refs(finished), operation: operation)) }
            return result
        }
    }

    private func next() {
        guard !pending.isEmpty else {
            running = nil
            return
        }
        let entry = pending.removeFirst()
        start(entry)
        entry.turn?.resume()
    }

    private func start(_ entry: Entry) {
        entry.start = .now
        running = entry
    }
}
