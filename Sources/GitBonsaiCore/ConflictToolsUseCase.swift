import GitEngine
import System

@MainActor
package final class ConflictToolsUseCase {
    private let context: RepositoryContext

    private var mergingFiles: Set<FilePath> = []

    package init(context: RepositoryContext) {
        self.context = context
    }

    package func isMerging(_ path: String) -> Bool {
        mergingFiles.contains(context.worktree.path.appending(path))
    }

    package func merge(_ path: String) async throws {
        let worktree = context.worktree
        let file = worktree.path.appending(path)
        guard mergingFiles.insert(file).inserted else { throw CancellationError() }
        defer { mergingFiles.remove(file) }
        let failure: Error?
        do {
            _ = try await MergeTools.run(for: path, in: worktree)
            failure = nil
        } catch {
            failure = error
        }
        // Even a failed external tool may have edited the file.
        if context.worktree.path == worktree.path { await context.refresh(notes: [.command("git mergetool --gui")]) }
        if let failure { throw failure }
    }

    package func compare(_ path: String, against stage: ConflictStage) async throws {
        try await DiffTools.run(forConflict: path, against: stage, in: context.worktree)
    }

    package func commits(touching paths: [String]) async throws -> [CommitSummary] {
        try await context.worktree.conflictCommits(touching: paths)
    }
}
