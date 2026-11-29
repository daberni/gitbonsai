import Foundation
import System
import Synchronization
import os

public struct GitCommandResult: Sendable {
    public let arguments: [String]
    public let stdout: Data
    public let stderr: String
    public let exitCode: Int32
    public let duration: TimeInterval

    public init(arguments: [String], stdout: Data, stderr: String, exitCode: Int32, duration: TimeInterval) {
        self.arguments = arguments
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.duration = duration
    }

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }

    /// The same result with stdout and stderr cut to their first `limit` bytes.
    func truncated(to limit: Int) -> GitCommandResult {
        guard stdout.count > limit || stderr.utf8.count > limit else { return self }
        let error = stderr.utf8.count > limit ? String(decoding: stderr.utf8.prefix(limit), as: UTF8.self) : stderr
        return GitCommandResult(arguments: arguments, stdout: stdout.prefix(limit), stderr: error, exitCode: exitCode, duration: duration)
    }
}

/// One record of the command log: every git invocation the app makes is visible to the user.
public struct GitCommandLogEntry: Sendable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public let result: GitCommandResult

    public init(id: UUID = UUID(), startedAt: Date, result: GitCommandResult) {
        self.id = id
        self.startedAt = startedAt
        self.result = result
    }
}

/// One line per git invocation in the unified log (subsystem `app.gitbonsai`, category `git`): the subcommand, duration and exit code in the clear, the arguments, the folder and on failure the start of stderr as private, credentials in URLs removed.
enum GitCommandTrace {
    private static let logger = Logger(subsystem: "app.gitbonsai", category: "git")
    private static let stderrExcerpt = 500

    static func write(_ result: GitCommandResult, in path: FilePath) {
        let folder = path.string
        let subcommand = subcommand(of: result.arguments)
        let arguments = redacted(result.arguments).joined(separator: " ")
        let milliseconds = Int(result.duration * 1_000)
        if result.exitCode == 0 {
            logger.debug("git \(subcommand, privacy: .public) [\(arguments, privacy: .private)] in \(folder, privacy: .private): exit 0, \(milliseconds, privacy: .public) ms")
        } else {
            let excerpt = String(result.stderr.prefix(stderrExcerpt))
            logger.error("git \(subcommand, privacy: .public) [\(arguments, privacy: .private)] in \(folder, privacy: .private): exit \(result.exitCode, privacy: .public), \(milliseconds, privacy: .public) ms: \(excerpt, privacy: .private)")
        }
    }

    /// The first argument that is no option and no option's value: `-c` and `-C` take one.
    static func subcommand(of arguments: [String]) -> String {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "-c" || argument == "-C" {
                index += 2
            } else if argument.hasPrefix("-") {
                index += 1
            } else {
                return argument
            }
        }
        return "git"
    }

    /// Arguments with the user and password of URLs (`https://user:token@host/…`) replaced, so a credential typed into a remote URL never reaches the log.
    static func redacted(_ arguments: [String]) -> [String] {
        arguments.map { argument in
            guard let scheme = argument.range(of: "://"), let at = argument[scheme.upperBound...].firstIndex(of: "@") else { return argument }
            let authority = argument[scheme.upperBound..<at]
            guard !authority.contains("/") else { return argument }
            return argument.replacingCharacters(in: scheme.upperBound..<at, with: "***")
        }
    }
}

/// git's output as a terminal shows it.
extension String {
    /// Lines as a terminal leaves them: progress overwrites itself with carriage returns, so only the last part of each line stays.
    var visibleLines: [String] {
        split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\r").last.map(String.init) ?? "" }
    }

    /// git's output with carriage-return progress collapsed and surrounding blank lines removed.
    var visibleText: String {
        visibleLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
