/// How an action a use case started ended.
package enum UseCaseOutcome: Equatable, Sendable {
    case succeeded
    case failed
    /// The user answered a prompt with nothing or no, or the action had nothing to do.
    case declined
}

/// What every use-case delegate hears: the action ended, and nothing it started runs afterwards.
@MainActor
package protocol UseCaseDelegate: AnyObject {
    func useCaseDidFinish(_ outcome: UseCaseOutcome)
}

extension UseCaseDelegate {
    package func useCaseDidFinish(_ outcome: UseCaseOutcome) {}
}
