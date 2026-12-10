import GitEngine

@MainActor
package protocol CreateTagDelegate: UseCaseDelegate {
    func createTagDetails(at target: CreateTagUseCase.Target, subject: String?, annotated: Bool) async -> (name: String, message: String?)?
    func createTagDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class CreateTagUseCase {
    package enum Target {
        case commit(ObjectName)
        case ref(Ref)

        fileprivate var revision: Revision {
            switch self {
            case .commit(let id): id.revision
            case .ref(let ref): ref.revision
            }
        }
    }

    package weak var delegate: (any CreateTagDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func createTag(at target: Target, subject: String?, annotated: Bool) {
        Task { [self] in
            guard let tag = await delegate?.createTagDetails(at: target, subject: subject, annotated: annotated) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            runner.run(failed: { failure in self.delegate?.createTagDidFail(failure) }, note: annotated ? "git tag -a" : "git tag", finished: { self.delegate?.useCaseDidFinish($0) }) {
                try await $0.repository.createTag(.tag(tag.name), at: target.revision, message: tag.message)
            }
        }
    }
}
