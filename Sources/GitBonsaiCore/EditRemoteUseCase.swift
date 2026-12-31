import GitEngine

@MainActor
package protocol EditRemoteDelegate: UseCaseDelegate {
    func remoteDetails(_ question: EditRemoteUseCase.Question) async -> EditRemoteUseCase.Request?
    func remoteEditDidFail(_ operation: EditRemoteUseCase.Operation, _ failure: ActionRunner.Failure)
}

@MainActor
package final class EditRemoteUseCase {
    private let runner: ActionRunner
    package weak var delegate: (any EditRemoteDelegate)?
    private let repository: Repository
    /// From the request until its answer, so a second request does not ask twice.
    private var isAsking = false

    package init(context: RepositoryContext) {
        repository = context.repository
        runner = context.runner
    }

    /// What adding or editing a remote starts from: a new remote, or the name and URL of the one to edit, and the names already taken.
    package struct Question {
        package enum Mode: Equatable {
            case add
            case edit(name: Remote, url: String)
        }

        package let mode: Mode
        /// Checks names as they are typed.
        package let repository: Repository
        package let existing: Set<Remote>
    }

    /// What git is asked to do: add a remote, or give an existing one another name or URL.
    package struct Request: Equatable {
        let name: Remote
        let url: String
        /// Fetches the new remote right away; only when adding.
        let fetch: Bool

        package init(name: Remote, url: String, fetch: Bool) {
            self.name = name
            self.url = url
            self.fetch = fetch
        }
    }

    package enum Operation { case add, fetch, edit }

    private func failed(_ operation: Operation) -> ActionRunner.FailureHandler {
        { failure in self.delegate?.remoteEditDidFail(operation, failure) }
    }

    package func add() {
        Task { delegate?.useCaseDidFinish(await addRemote()) }
    }

    package func edit(_ remote: Remote) {
        Task { delegate?.useCaseDidFinish(await change(remote)) }
    }

    /// Asks for a new remote, or for another name or URL of `edited`, whose current URL comes along; nil when the user leaves it or is being asked already.
    private func ask(editing edited: Remote? = nil) async -> (request: Request, currentURL: String)? {
        guard !isAsking else { return nil }
        isAsking = true
        defer { isAsking = false }
        let remotes = (try? await repository.remotes()) ?? []
        let url = remotes.first { $0 == edited }?.url ?? ""
        let mode: Question.Mode = edited.map { .edit(name: $0, url: url) } ?? .add
        guard let request = await delegate?.remoteDetails(Question(mode: mode, repository: repository, existing: Set(remotes))) else { return nil }
        return (request, url)
    }

    private func addRemote() async -> UseCaseOutcome {
        guard let (request, _) = await ask() else { return .declined }
        guard await runner.perform(failed: failed(.add), note: "git remote add", { try await $0.repository.addRemote(request.name, url: request.url) }) == nil else { return .failed }
        guard request.fetch else { return .succeeded }
        let fetch = FetchVariant.remote(request.name, prune: false)
        let error = await runner.perform(failed: failed(.fetch), note: fetch.commandLine) { try await $0.repository.fetch(fetch) }
        return error == nil ? .succeeded : .failed
    }

    private func change(_ remote: Remote) async -> UseCaseOutcome {
        guard let (request, url) = await ask(editing: remote), request.name != remote || request.url != url else { return .declined }
        if request.name != remote {
            guard await runner.perform(failed: failed(.edit), note: "git remote rename", { try await $0.repository.renameRemote(remote, to: request.name) }) == nil else { return .failed }
        }
        guard request.url != url else { return .succeeded }
        let error = await runner.perform(failed: failed(.edit), note: "git remote set-url") { try await $0.repository.setRemoteURL(request.name, url: request.url) }
        return error == nil ? .succeeded : .failed
    }
}
