import Foundation
import Synchronization
import System

/// Reads sizes and contents of objects through one running `git cat-file --batch-command` instead of a git process per question.
///
/// There is one per working tree, because git resolves `HEAD:<path>` and `:<path>` in the folder it runs in. git starts with the first request, exits after `idleTime` without one, with `stop()` when the tab closes, and with the reader or the app, whose end closes its stdin.
///
/// - Requests are answered one at a time in the order they came; an answer takes well under a millisecond, unless the content is large.
/// - git looks up objects and refs afresh for every request but reads the index only once. A request for an index entry (`:<path>`) therefore restarts git when the index file has changed since.
/// - A git that died is replaced and the request asked again, once.
/// - A cancelled request leaves the queue at once; one git is already answering is read to its end, which keeps git for the next request, or git is stopped when that takes longer than `cancellationGrace`, as when a partial clone fetches the object first.
actor ObjectReader {
    /// The first git with `cat-file -Z`, which ends answers with NUL too. Before, only requests are (`-z`), so a name with a newline would break the answer that repeats it; such a name gets a git of its own.
    static let nulTerminatedAnswers = GitVersion(major: 2, minor: 42, patch: 0)
    static let cancellationGrace: Duration = .milliseconds(250)

    private let runner: GitRunner
    private let idleTime: Duration
    private let requests = SerialQueue()
    private var current: Running?
    private var idleTimer: Task<Void, Never>?

    /// A git that runs, with what it was started on.
    private struct Running {
        let process: ObjectReaderProcess
        let folder: FileIdentity
        /// The index as it was before the first index entry was asked for.
        var index: IndexState?
    }

    private struct IndexState {
        let path: String
        /// Nil while the repository has no index yet.
        let identity: FileIdentity?
    }

    init(runner: GitRunner, idleTime: Duration = .seconds(30)) {
        self.runner = runner
        self.idleTime = idleTime
    }

    deinit {
        idleTimer?.cancel()
        current?.process.close()
    }

    /// The process that answers now, for tests.
    var processID: pid_t? { current.flatMap { $0.process.hasEnded ? nil : $0.process.processID } }

    /// The object's size in bytes, read without its content; nil when the repository has no such object, as for a submodule's commit.
    func size(of name: Revision) async throws -> Int? {
        if try await needsOwnProcess(name) {
            let result = try await runner.run(["cat-file", "-s", name.rawValue], accepting: [0, 128])
            return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard case .object(_, _, let size) = try await ask(.info, name).header else { return nil }
        return size
    }

    /// The content of a blob, however large: ask for `size(of:)` first where there is a limit. Throws `GitError` when there is no such blob.
    func blob(_ name: Revision) async throws -> Data {
        if try await needsOwnProcess(name) { return try await runner.run(["cat-file", "blob", name.rawValue]).stdout }
        let response = try await ask(.contents, name)
        guard case .object(_, "blob", _) = response.header else {
            throw GitError(arguments: ["cat-file", "blob", name.rawValue], exitCode: 128, stderr: "fatal: Not a valid blob name \(name)")
        }
        return response.content
    }

    private func needsOwnProcess(_ name: Revision) async throws -> Bool {
        guard name.rawValue.utf8.contains(UInt8(ascii: "\n")) else { return false }
        return await !answersEndWithNUL()
    }

    private func answersEndWithNUL() async -> Bool {
        await GitRunner.cachedVersion(ofGitAt: runner.gitPath).map { $0 >= Self.nulTerminatedAnswers } == true
    }

    // MARK: Requests

    private func ask(_ command: ObjectReaderProcess.Command, _ name: Revision) async throws -> ObjectResponse {
        try await requests.enqueue { try await self.answer(command, name) }
    }

    private func answer(_ command: ObjectReaderProcess.Command, _ name: Revision) async throws -> ObjectResponse {
        idleTimer?.cancel()
        defer { stopWhenIdle() }
        do {
            return try await askOnce(command, name)
        } catch is ObjectReaderProcess.Ended {
            try Task.checkCancellation()
            return try await askOnce(command, name)
        }
    }

    private func askOnce(_ command: ObjectReaderProcess.Command, _ name: Revision) async throws -> ObjectResponse {
        let process = try await process(for: name)
        let startedAt = Date()
        let response = try await process.ask(command, name.rawValue)
        await runner.record(ObjectRequestRecord(arguments: process.arguments + [command.rawValue, name.rawValue], command: command.rawValue, answer: response.header.summary, startedAt: startedAt, duration: Date().timeIntervalSince(startedAt), processID: process.processID))
        try Task.checkCancellation()
        return response
    }

    // MARK: The process

    /// The running git, or a new one when it ended, its folder was replaced or `name` is an index entry and the index has changed.
    private func process(for name: Revision) async throws -> ObjectReaderProcess {
        guard let folder = FileIdentity(at: runner.repositoryPath.string) else {
            stop()
            throw MissingWorkingDirectory(path: runner.repositoryPath)
        }
        if let running = current, running.process.hasEnded || !running.folder.isSameFile(as: folder) { stop() }
        // Read before git reads the index: a change in between restarts git once more than needed, but never leaves an old entry.
        var index: IndexState?
        if name.rawValue.hasPrefix(":") {
            let path = if let known = current?.index?.path { known } else { try await indexPath() }
            index = IndexState(path: path, identity: FileIdentity(at: path))
            if let known = current?.index, known.identity != index?.identity { stop() }
        }
        if let running = current {
            if running.index == nil { current?.index = index }
            return running.process
        }
        let arguments = ["cat-file", "--batch-command", await answersEndWithNUL() ? "-Z" : "-z"]
        let process = try ObjectReaderProcess(arguments: arguments, runner: runner)
        current = Running(process: process, folder: folder, index: index)
        return process
    }

    private func indexPath() async throws -> String {
        let result = try await runner.run(["rev-parse", "--path-format=absolute", "--git-path", "index"])
        return result.stdoutString.trimmingCharacters(in: .newlines)
    }

    /// Ends git once it has answered the request it is on; the next request starts another.
    func stop() {
        current?.process.close()
        current = nil
    }

    private func stopWhenIdle() {
        idleTimer = Task { [weak self, idleTime] in
            try? await Task.sleep(for: idleTime)
            await self?.stopAfterIdleTime()
        }
    }

    /// Runs in the timer's task, which the next request cancels.
    private func stopAfterIdleTime() {
        if !Task.isCancelled { stop() }
    }
}

private extension ObjectHeader {
    var summary: String {
        switch self {
        case .object(_, let type, let size): "\(type) \(size)"
        case .absent(let word): word
        }
    }
}

/// Tells whether a file is still the one it was. git replaces the index by renaming a new file over it, so every change shows in the inode, whatever the clock's resolution.
private struct FileIdentity: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let modified: [Int]

    /// Nil when there is no such file.
    init?(at path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }

    /// The same file or folder, whatever it holds now.
    func isSameFile(as other: FileIdentity) -> Bool {
        device == other.device && inode == other.inode
    }
}

/// One running `git cat-file --batch-command`, which answers one request at a time.
private final class ObjectReaderProcess: Sendable {
    enum Command: String, Sendable {
        case info, contents
    }

    /// git ended, or answered what is no answer, before the request was done.
    struct Ended: Error, LocalizedError {
        let stderr: String

        var errorDescription: String? { "git cat-file ended unexpectedly. \(stderr)" }
    }

    private struct Request {
        var parser: ObjectResponseParser
        let answered: CheckedContinuation<ObjectResponse, Error>
    }

    /// What the threads that read git's output share with the request.
    private final class Exchange: Sendable {
        struct State {
            var request: Request?
            var count = 0
            var ended: Ended?
        }

        let state = Mutex(State())

        func received(_ chunk: Data) {
            state.withLock { state in
                guard state.request != nil else { return }
                do {
                    guard let response = try state.request?.parser.feed(chunk) else { return }
                    state.request?.answered.resume(returning: response)
                } catch {
                    // The next request cannot be told from the rest of this answer.
                    state.ended = Ended(stderr: "unexpected output")
                    state.request?.answered.resume(throwing: Ended(stderr: "unexpected output"))
                }
                state.request = nil
            }
        }

        func finish(_ reason: Ended) {
            state.withLock { state in
                state.ended = reason
                state.request?.answered.resume(throwing: reason)
                state.request = nil
            }
        }
    }

    let arguments: [String]
    let processID: pid_t
    private let execution: ProcessExecution
    private let exchange: Exchange
    private let terminator: UInt8

    init(arguments: [String], runner: GitRunner) throws {
        let exchange = Exchange()
        let (execution, processID) = try runner.startObjectReader(arguments) { exchange.received($0) }
        self.arguments = arguments
        self.exchange = exchange
        self.execution = execution
        self.processID = processID
        terminator = arguments.contains("-Z") ? 0 : UInt8(ascii: "\n")
        let folder = runner.repositoryPath
        GitCommandTrace.objectReaderStarted(processID, arguments: arguments, in: folder)
        Task {
            let outcome = try? await execution.outcome()
            exchange.finish(Ended(stderr: outcome?.stderr ?? ""))
            GitCommandTrace.objectReaderEnded(processID, requests: exchange.state.withLock { $0.count }, outcome: outcome, in: folder)
        }
    }

    var hasEnded: Bool { exchange.state.withLock { $0.ended != nil } }

    func ask(_ command: Command, _ name: String) async throws -> ObjectResponse {
        let number = exchange.state.withLock { state in
            state.count += 1
            return state.count
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ended = exchange.state.withLock { state in
                    if state.ended == nil { state.request = Request(parser: ObjectResponseParser(terminator: terminator, readsContent: command == .contents), answered: continuation) }
                    return state.ended
                }
                if let ended { return continuation.resume(throwing: ended) }
                execution.send(Data("\(command.rawValue) \(name)\0".utf8))
            }
        } onCancel: {
            Task { [exchange, execution] in
                try? await Task.sleep(for: ObjectReader.cancellationGrace)
                let isAnswering = exchange.state.withLock { $0.request != nil && $0.count == number }
                if isAnswering { execution.terminate() }
            }
        }
    }

    /// Lets git exit by itself at the end of its input.
    func close() {
        execution.closeInput()
    }
}
