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
        process.executableURL = URL(fileURLWithPath: GitRunner.defaultGitPath())
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        process.arguments = ["-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try! process.run()
        process.waitUntilExit()
        let commonDirectory = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        self = Worktree(path: path, head: nil, isMain: false, repository: Repository(commonDirectory: commonDirectory))
    }
}

extension FixtureRepo {
    var worktree: Worktree { Worktree(opening: path) }
    var repository: Repository { worktree.repository }
}
