import Foundation
import GitEngine

@MainActor
package protocol FetchDelegate: UseCaseDelegate {
    func fetchDidFail(_ error: Error)
}

/// Fetches remote refs and refreshes the tab's repository state and history.
@MainActor
package final class FetchUseCase {
    package weak var delegate: (any FetchDelegate)?
    private let context: RepositoryContext

    private var remoteActivity: RemoteActivity { context.state.remoteActivity }

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// A fetch the user asked for: its failure goes to the delegate. A cancelled fetch ends as declined; one that adopted a fetch already under way as succeeded.
    package func run(_ variant: FetchVariant) {
        Task { [self] in
            guard let error = await fetch(variant) else { return end(.succeeded) }
            if error is CancellationError { return end(.declined) }
            delegate?.fetchDidFail(error)
            end(.failed)
        }
    }

    private func end(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    /// Runs one fetch variant; the status line names the command and its duration. Returns git's error so the caller can show its message.
    /// New remote commits only enter the history through the log, so the fetch ends with an in-place refresh, which reads it when a ref points at a commit that is not loaded. A failed fetch may still have moved some refs.
    /// An automatic (`background`) fetch shows and cancels like one the user started. A fetch asked for while one runs, automatic or not, adopts it: it starts no second git fetch and returns nil. A cancelled fetch returns `CancellationError`, which callers treat as no failure.
    package func fetch(_ variant: FetchVariant, background: Bool = false) async -> Error? {
        if remoteActivity.isActive(.fetch) { return nil }
        return await remoteActivity.run(.fetch) { [self] in await performFetch(variant, background: background) }
    }

    private func performFetch(_ variant: FetchVariant, background: Bool) async -> Error? {
        context.loader?.setNotes([.command("\(variant.commandLine) …")])
        let interval = Signposts.begin("fetch", variant.commandLine)
        defer { interval.end() }
        let start = ContinuousClock.now
        let remotes = RemoteFetchStates.remotes(of: variant, configured: context.state.snapshot.remotes)
        let remoteFetch = context.state.remoteFetch
        remoteFetch.began(remotes)
        Log.useCase.info("start \(background ? "automatic fetch" : "fetch", privacy: .public) \(variant.commandLine, privacy: .private)")
        do {
            let activity = remoteActivity
            try await context.repository.fetch(variant) { progress in Task { @MainActor in activity.reportFetch(progress) } }
            Log.useCase.info("succeeded \(background ? "automatic fetch" : "fetch", privacy: .public) \(variant.commandLine, privacy: .private) in \(start.duration(to: .now), privacy: .public)")
            remoteFetch.finished(remotes, at: Date(), failure: nil)
            // A fetch moves no local branch and no HEAD, so it never takes the view to HEAD, whether the user or the timer started it.
            await context.loader?.fetchDidFinish(.completed(variant.commandLine, elapsed: start.duration(to: .now)))
            return nil
        } catch is CancellationError {
            Log.useCase.info("cancelled \(background ? "automatic fetch" : "fetch", privacy: .public) \(variant.commandLine, privacy: .private)")
            remoteFetch.cancelled(remotes)
            await Task { await context.loader?.fetchDidFinish(.cancelled(variant.commandLine)) }.value
            return CancellationError()
        } catch {
            Log.useCase.error("failed \(background ? "automatic fetch" : "fetch", privacy: .public) \(variant.commandLine, privacy: .private) after \(start.duration(to: .now), privacy: .public): \(Log.kind(of: error), privacy: .public) \(String(describing: error), privacy: .private)")
            remoteFetch.finished(remotes, at: Date(), failure: Self.message(of: error))
            await context.loader?.fetchDidFinish(.failed(variant.commandLine, elapsed: start.duration(to: .now), error: error))
            return error
        }
    }

    /// git's own words where it gave some; the remote's tooltip shows them.
    private static func message(of error: Error) -> String {
        if let gitError = error as? GitError, !gitError.visibleText.isEmpty { return gitError.visibleText }
        return String(describing: error)
    }
}
