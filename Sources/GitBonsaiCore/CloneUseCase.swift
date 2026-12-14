import Foundation
import GitEngine
import System

/// Runs a clone independently of its progress display and owns the operation's trace.
package struct CloneUseCase: Sendable {
    private let gitPath: FilePath
    private let trace: TraceSink

    package init(gitPath: FilePath, trace: TraceSink) {
        self.gitPath = gitPath
        self.trace = trace
    }

    package func run(url: String, to destination: FilePath, options: CloneOptions, progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        trace.note("clone", (["git", "clone", "--progress"] + options.arguments + ["--", url, destination.string]).joined(separator: " "))
        do {
            try await Signposts.measure("clone", url) {
                try await Repository.clone(url: url, to: destination, options: options, gitPath: gitPath, progress: progress)
            }
            trace.note("clone", "cloned into \(destination)")
        } catch is CancellationError {
            trace.note("clone", "cancelled, folder left behind: \(FileManager.default.fileExists(atPath: destination.string))")
            throw CancellationError()
        } catch {
            trace.note("clone", "failed: \(error)")
            throw error
        }
    }
}
