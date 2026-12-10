import GitBonsaiTestSupport
import System
import Foundation
import XCTest
@testable import GitEngine

extension Worktree {
    func collectLog(_ options: LogOptions = LogOptions()) async throws -> [Commit] {
        var commits: [Commit] = []
        for try await commit in log(options) { commits.append(commit) }
        return commits
    }
}

extension Worktree {
    /// The worktree at `path` with its repository, found through `git rev-parse --git-common-dir`.
    init(opening path: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: GitRunner.defaultGitPath().string)
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        process.arguments = ["-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try! process.run()
        process.waitUntilExit()
        let commonDirectory = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        self = Worktree(path: FilePath(path), head: nil, isMain: false, repository: Repository(commonDirectory: FilePath(commonDirectory)))
    }
}

extension FixtureRepo {
    var worktree: Worktree { Worktree(opening: path) }
    var repository: Repository { worktree.repository }
}

extension Commit {
    /// A commit with only what a rebase plan reads: its name, parents and message.
    init(id: ObjectName, parents: [ObjectName], message: String) {
        self.init(id: id, parents: parents, authorName: "", authorEmail: "", authorDate: Date(timeIntervalSince1970: 0), committerName: "", committerEmail: "", committerDate: Date(timeIntervalSince1970: 0), message: message)
    }
}
