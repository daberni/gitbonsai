import Foundation

/// Runs operations one after another, first come first served.
actor SerialQueue {
    private var busy = false
    /// Callers waiting for the lock, first come first served.
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    /// Runs `operation` once every earlier one has finished. A caller cancelled while it waits leaves the queue at once with `CancellationError`; its operation never starts.
    func enqueue<Result: Sendable>(_ operation: @Sendable () async throws -> Result) async throws -> Result {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async throws {
        guard busy else {
            busy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Hands the lock straight to the next caller, so `busy` stays set.
    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().continuation.resume()
        }
    }
}
