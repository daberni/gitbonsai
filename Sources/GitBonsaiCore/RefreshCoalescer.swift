import Foundation
/// Folds refresh triggers that arrive together into one run: the app becoming active and a tab becoming visible come within a few milliseconds of each other.
///
/// A trigger while a run is only scheduled joins it. A trigger after the run started reading may have missed what caused it, so exactly one more run follows.
package struct RefreshCoalescer: Sendable, Equatable {
    package enum State: Sendable, Equatable {
        case idle
        case scheduled
        case running(rerun: Bool)
    }

    private(set) var state: State = .idle

    package init() {}

    /// Returns true when the caller has to schedule a run.
    package mutating func request() -> Bool {
        switch state {
        case .idle:
            state = .scheduled
            return true
        case .scheduled:
            return false
        case .running:
            state = .running(rerun: true)
            return false
        }
    }

    /// The scheduled run starts reading the repository now.
    package mutating func begin() {
        guard state == .scheduled else { return }
        state = .running(rerun: false)
    }

    /// Returns true when a trigger arrived during the run and the caller has to schedule another one.
    package mutating func finish() -> Bool {
        guard case .running(let rerun) = state else { return false }
        state = rerun ? .scheduled : .idle
        return rerun
    }
}
