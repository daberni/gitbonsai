import GitEngine

@MainActor
package protocol FileChangesDelegate: AnyObject {
    func filesDidChange()
}

@MainActor
package protocol RestoreFilesDelegate: FileChangesDelegate {
    func restoreFilesShouldOverwrite(_ files: [RestoreSource]) async -> Bool
    func restoreFilesDidFail(_ error: Error)
}

@MainActor
package final class RestoreFilesUseCase {
    package weak var delegate: (any RestoreFilesDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// Asks only when something local would be lost: an edit, a staged change, or an untracked file at the same path.
    package func restore(_ paths: [String], of commit: Commit) {
        guard !paths.isEmpty else { return }
        let worktree = context.worktree
        Task {
            do {
                let sources = try await worktree.restoreSources(for: paths, of: commit)
                if try await worktree.hasLocalChanges(at: paths) {
                    guard await delegate?.restoreFilesShouldOverwrite(sources) == true else { return }
                }
                let commands = sources.map { "git restore --source=\($0.revision.short)" }
                try await context.write(operation: commands.joined(separator: " · ")) { try await worktree.restore(sources) }
                await context.refresh(notes: commands.map(StatusLine.Note.command))
            } catch {
                delegate?.restoreFilesDidFail(error)
                await context.refresh()
            }
            delegate?.filesDidChange()
        }
    }
}
