import GitEngine

@MainActor
package protocol SetBranchUpstreamDelegate: UseCaseDelegate {
    func branchUpstreamChoice(for question: SetBranchUpstreamUseCase.Question) async -> SetBranchUpstreamUseCase.Choice?
    func branchUpstreamDidFail(_ failure: ActionRunner.Failure)
}

/// Sets or removes a local branch's upstream.
@MainActor
package final class SetBranchUpstreamUseCase {
    package struct Question {
        package let branch: Ref
        package let catalog: RefCatalog
        package let suggested: RefCatalog.Item?
        package let canRemove: Bool
    }

    package enum Choice {
        case set(Ref)
        case remove
    }

    package weak var delegate: (any SetBranchUpstreamDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package func setUpstream(of branch: Ref) {
        let refs = context.state.snapshot.refs
        let catalog = RefCatalog.remoteBranches(refs)
        let current = refs.branch(branch)?.upstream?.trackingBranch
        let suggested = if let current { catalog.item(for: current) } else { catalog.suggestedUpstream(for: branch) }
        let question = Question(branch: branch, catalog: catalog, suggested: suggested, canRemove: current != nil)
        Task { [self] in
            guard let choice = await delegate?.branchUpstreamChoice(for: question) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }

            let upstream: Ref? = switch choice {
            case .set(let ref): ref
            case .remove: nil
            }
            guard upstream != context.state.snapshot.refs.branch(branch)?.upstream?.trackingBranch else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            let note = upstream == nil ? "git branch --unset-upstream" : "git branch --set-upstream-to"
            context.runner.run(failed: { failure in self.delegate?.branchUpstreamDidFail(failure) }, note: note, finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.repository.setUpstream(of: branch, to: upstream) }
        }
    }
}
