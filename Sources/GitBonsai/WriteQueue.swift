import Foundation
import GitEngine

/// The writes of one tab, run one after another: two at once would fail on git's index lock or record each other's undo point.
/// A write started while another runs waits its turn. The same operation already waiting is not queued twice, and a waiting write can be cancelled; both end with `CancellationError`, which `Prompting` does not report.
@MainActor
final class WriteQueue {
    /// One write, named by its git command.
    final class Entry: Identifiable {
        let id = UUID()
        let operation: String
        fileprivate var turn: CheckedContinuation<Bool, Never>?

        fileprivate init(operation: String) {
            self.operation = operation
        }
    }

    /// The write under way, if any.
    private(set) var running: Entry?
    /// The writes waiting their turn, oldest first.
    private(set) var pending: [Entry] = []

    var isIdle: Bool { running == nil }

    /// Runs `body` once every write queued before it has finished.
    func run<T>(operation: String, _ body: () async throws -> T) async throws -> T {
        let entry = Entry(operation: operation)
        if running != nil {
            guard !pending.contains(where: { $0.operation == operation }) else { throw CancellationError() }
            pending.append(entry)
            // `next()` hands the turn over with `running` already set, so nothing started meanwhile overtakes this write.
            let started = await withCheckedContinuation { entry.turn = $0 }
            guard started else { throw CancellationError() }
        } else {
            running = entry
        }
        defer { next() }
        return try await body()
    }

    /// Runs a write of `worktree` in its turn. With `undo`, `offer` receives the undo offer once the write moved HEAD or a ref of that scope; `operation` is the git command it names.
    func run<T>(undo scope: UndoScope?, in worktree: Worktree, operation: String, offer: (UndoOffer) -> Void, _ body: () async throws -> T) async throws -> T {
        try await run(operation: operation) {
            guard let scope else { return try await body() }
            let point = await worktree.undoPoint(watching: scope.refs, reset: scope.reset)
            let result = try await body()
            if let finished = await worktree.finishUndoPoint(point) { offer(UndoOffer(step: .refs(finished), operation: operation)) }
            return result
        }
    }

    /// Takes a waiting write out of the queue; it ends without running.
    func cancel(_ entry: Entry) {
        guard let index = pending.firstIndex(where: { $0 === entry }) else { return }
        pending.remove(at: index)
        entry.turn?.resume(returning: false)
    }

    private func next() {
        guard !pending.isEmpty else {
            running = nil
            return
        }
        let entry = pending.removeFirst()
        running = entry
        entry.turn?.resume(returning: true)
    }
}
