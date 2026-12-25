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

/// One request a running `git cat-file --batch-command` answered.
struct ObjectRequestRecord: Sendable {
    /// As a call of its own: `cat-file --batch-command info HEAD:a.txt`.
    let arguments: [String]
    let command: String
    /// git's header without the name asked for: `blob 1234`, or `missing`.
    let answer: String
    let startedAt: Date
    let duration: TimeInterval
    let processID: pid_t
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

    /// A request to a running `git cat-file`: what was asked and the answer's type and size, with the process that ties it to the lines of its start and exit. Most take well under a millisecond.
    static func write(_ request: ObjectRequestRecord, in path: FilePath) {
        let arguments = request.arguments.joined(separator: " ")
        let microseconds = Int(request.duration * 1_000_000)
        logger.debug("git cat-file \(request.command, privacy: .public) [\(arguments, privacy: .private)] in \(path.string, privacy: .private): \(request.answer, privacy: .public), \(microseconds, privacy: .public) µs, process \(request.processID, privacy: .public)")
    }

    static func objectReaderStarted(_ processID: pid_t, arguments: [String], in path: FilePath) {
        logger.debug("git cat-file started [\(arguments.joined(separator: " "), privacy: .private)] in \(path.string, privacy: .private): process \(processID, privacy: .public)")
    }

    /// `outcome` is nil for a process the app stopped.
    static func objectReaderEnded(_ processID: pid_t, requests: Int, outcome: ProcessOutcome?, in path: FilePath) {
        guard let outcome else {
            logger.debug("git cat-file stopped in \(path.string, privacy: .private): process \(processID, privacy: .public), \(requests, privacy: .public) requests")
            return
        }
        let seconds = Int(outcome.duration)
        if outcome.exitCode == 0 {
            logger.debug("git cat-file ended in \(path.string, privacy: .private): exit 0, process \(processID, privacy: .public), \(requests, privacy: .public) requests in \(seconds, privacy: .public) s")
        } else {
            let excerpt = String(outcome.stderr.prefix(stderrExcerpt))
            logger.error("git cat-file ended in \(path.string, privacy: .private): exit \(outcome.exitCode, privacy: .public), process \(processID, privacy: .public), \(requests, privacy: .public) requests in \(seconds, privacy: .public) s: \(excerpt, privacy: .private)")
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
