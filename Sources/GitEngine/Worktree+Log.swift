import Foundation
import Synchronization

extension Worktree {
    /// Streams commits in the order git emits them for `options.order`, always children before parents.
    /// A repository without any commits yields an empty stream instead of git's "does not have any commits" error.
    public func log(_ options: LogOptions = LogOptions()) -> AsyncThrowingStream<Commit, Error> {
        let runner = runner
        let repository = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = LogParser()
                do {
                    let headExists = await repository.revisionExists("HEAD")
                    let chunks = runner.stream(options.arguments(includingHead: headExists))
                    for try await chunk in chunks {
                        for commit in parser.feed(chunk) { continuation.yield(commit) }
                    }
                    for commit in parser.finish() { continuation.yield(commit) }
                    continuation.finish()
                } catch let error as GitError where error.kind == .unbornBranch {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func status() async throws -> RepositoryStatus {
        let result = try await runner.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"])
        return MergeToolRuns.hidingTemporaryFiles(in: try StatusParser.parse(result.stdout), repositoryPath: path)
    }
    /// The IDs of the history in the order the history's `git log` lists them, for the stash commits it adds. Cheaper than the log: no message is read.
    public func historyOrder(_ order: HistoryOrder, stashCommits: [ObjectName]) async throws -> [ObjectName] {
        var options = LogOptions()
        options.order = order
        options.stashCommits = stashCommits
        let result = try await runner.run(options.revListArguments(includingHead: await revisionExists("HEAD")))
        return result.stdoutString.split(separator: "\n").map { ObjectName(String($0)) }
    }
}
