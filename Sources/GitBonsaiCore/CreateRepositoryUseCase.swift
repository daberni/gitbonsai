import Foundation
import GitEngine
import System

/// Creates a new repository in a folder the user chose and owns the operation's trace.
package struct CreateRepositoryUseCase: Sendable {
    private let gitPath: FilePath
    private let trace: TraceSink

    package init(gitPath: FilePath, trace: TraceSink) {
        self.gitPath = gitPath
        self.trace = trace
    }

    package func run(in folder: FilePath) async throws {
        trace.note("init", "git init -- \(folder)")
        do {
            try await Repository.initialize(at: folder, gitPath: gitPath)
        } catch {
            trace.note("init", "failed: \(error)")
            throw error
        }
    }
}
