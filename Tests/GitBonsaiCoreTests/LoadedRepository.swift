import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// A fixture repository loaded the way a tab loads it, without a tab: its state, write queue and use cases.
@MainActor
final class LoadedRepository {
    let loader: RepositoryLoader
    /// The status line notes of the last action.
    private(set) var notes: [StatusLine.Note] = []

    var context: RepositoryContext { loader.repositoryContext }
    var state: RepositoryState { loader.state }
    var checkout: CheckoutUseCase { CheckoutUseCase(context: context, upstreamUpdate: UpstreamUpdateUseCase(context: context)) }

    init(_ repo: FixtureRepo, gitPath: FilePath = GitRunner.defaultGitPath()) async throws {
        loader = RepositoryLoader(worktree: try await Worktree.open(containing: FilePath(repo.path), gitPath: gitPath), historyOrder: .date)
        loader.onActivity = { [weak self] activity in
            if case .actionNotes(let notes) = activity { self?.notes = notes }
        }
        loader.load()
        try await waitUntil { !self.loader.isLoading }
    }

    func ref(_ name: String) throws -> Ref {
        try XCTUnwrap(state.snapshot.refs.refs.first { $0.shortName == name }, "no ref \(name)")
    }

    func commit(_ id: ObjectName) throws -> Commit {
        try XCTUnwrap(state.history.commits.first { $0.id == id }, "no commit \(id)")
    }

    func commit(subject: String) throws -> Commit {
        try XCTUnwrap(state.history.commits.first { $0.subject == subject }, "no commit \(subject)")
    }
}
