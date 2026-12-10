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
        guard !isAsking else {
            delegate?.useCaseDidFinish(.declined)
            return
        }
        isAsking = true
        Task {
            let existing = Set((try? await repository.remotes()) ?? [])
            let request = await delegate?.remoteDetails(Question(mode: .add, repository: repository, existing: existing))
            isAsking = false
            guard let request else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            guard await runner.perform(failed: failed(.add), note: "git remote add", { try await $0.repository.addRemote(request.name, url: request.url) }) == nil else {
                delegate?.useCaseDidFinish(.failed)
                return
            }
            guard request.fetch else {
                delegate?.useCaseDidFinish(.succeeded)
                return
            }
            let fetch = FetchVariant.remote(request.name, prune: false)
            let error = await runner.perform(failed: failed(.fetch), note: fetch.commandLine) { try await $0.repository.fetch(fetch) }
            delegate?.useCaseDidFinish(error == nil ? .succeeded : .failed)
        }
    }

    package func edit(_ remote: Remote) {
        guard !isAsking else {
            delegate?.useCaseDidFinish(.declined)
            return
        }
        isAsking = true
        Task {
            let remotes = (try? await repository.remotes()) ?? []
            let url = remotes.first { $0 == remote }?.url ?? ""
            let request = await delegate?.remoteDetails(Question(mode: .edit(name: remote, url: url), repository: repository, existing: Set(remotes)))
            isAsking = false
            guard let request, request.name != remote || request.url != url else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            if request.name != remote {
                guard await runner.perform(failed: failed(.edit), note: "git remote rename", { try await $0.repository.renameRemote(remote, to: request.name) }) == nil else {
                    delegate?.useCaseDidFinish(.failed)
                    return
                }
            }
            var error: Error?
            if request.url != url {
                error = await runner.perform(failed: failed(.edit), note: "git remote set-url") { try await $0.repository.setRemoteURL(request.name, url: request.url) }
            }
            delegate?.useCaseDidFinish(error == nil ? .succeeded : .failed)
        }
    }
}
