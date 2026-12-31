import Foundation
import GitEngine
import System

/// Builds throwaway repositories with the real git binary. Each fixture lives in its own temp dir and is removed on `tearDown` of the owning test.
package final class FixtureRepo {
    package let url: URL
    package var path: String { url.path }

    /// `objectFormat` `sha256` makes a repository with 64-character object IDs.
    package convenience init(name: String = "fixture", objectFormat: String = "sha1") throws {
        try self.init(at: FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-\(name)-\(UUID().uuidString)", isDirectory: true), objectFormat: objectFormat)
    }

    /// A repository in a given folder, for tests that lay out several repositories in one tree.
    package init(at url: URL, objectFormat: String = "sha1") throws {
        TestGitEnvironment.isolate()
        self.url = url
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Identity, signing and the default branch come from the isolated global config.
        try git("init", "-q", "-b", "main", "--object-format=\(objectFormat)")
    }

    /// A repository that already exists, such as a clone, to run git in.
    package init(existing url: URL) {
        TestGitEnvironment.isolate()
        self.url = url
    }

    package func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Stands in for the user's Trash; it goes away with the repository, and git does not see it.
    private var trash: URL { url.appendingPathComponent(".git/test-trash", isDirectory: true) }

    package var moveToTrash: @Sendable (URL) throws -> Void {
        { [trash] file in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// The names of the files in the Trash.
    package var trashed: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).sorted()
    }

    /// A git for this repository that runs `script` before it passes the call on, for a command that fails or for what happens between two commands of one operation; `$git` is the real one.
    package func git(running script: String) throws -> FilePath {
        let wrapper = url.appendingPathComponent(".git/wrapped-git")
        try "#!/bin/sh\ngit='\(TestGitEnvironment.gitPath)'\n\(script)\nexec \"$git\" \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        return FilePath(wrapper.path)
    }

    /// Object and ref names go in as git prints them.
    @discardableResult
    package func git(_ arguments: any FixtureArgument...) throws -> String {
        try git(arguments.map(\.description))
    }

    @discardableResult
    package func git(_ arguments: [String], date: String? = nil) throws -> String {
        let process = Process()
        // The git the engine runs, so fixtures and engine agree on formats.
        process.executableURL = URL(fileURLWithPath: TestGitEnvironment.gitPath.string)
        process.arguments = arguments
        process.currentDirectoryURL = url
        let fixedDate = date ?? "2024-01-01T12:00:00+0000"
        // Tests started from a hook or `git rebase --exec` inherit `GIT_DIR` and `GIT_INDEX_FILE`, which would send the fixture's commands to that repository. Only the isolation set below stays.
        let inherited = ProcessInfo.processInfo.environment.filter { name, _ in !name.hasPrefix("GIT_") || TestGitEnvironment.isolation.contains(name) }
        process.environment = inherited.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_AUTHOR_DATE": fixedDate, "GIT_COMMITTER_DATE": fixedDate]) { $1 }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        // `waitUntilExit` polls the run loop and adds about 65 ms to every command; the termination handler reports the exit at once.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard process.terminationStatus == 0 else {
            throw FixtureError(command: arguments.joined(separator: " "), stderr: String(decoding: errorOutput, as: UTF8.self))
        }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    package func write(_ relativePath: String, _ contents: String) throws {
        let file = url.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Writes a file, stages it and commits. Returns the new commit SHA.
    @discardableResult
    package func commit(_ message: String, file: String = "file.txt", contents: String? = nil) throws -> ObjectName {
        try write(file, contents ?? "\(message)\n")
        try git("add", "-A")
        try git("commit", "-q", "-m", message)
        return try objectName("HEAD")
    }

    /// A commit with author and committer date `date` (ISO 8601), for tests that depend on git's date order.
    @discardableResult
    package func commit(_ message: String, date: String) throws -> ObjectName {
        try write("file.txt", "\(message)\n")
        try git("add", "-A")
        try git(["commit", "-q", "-m", message], date: date)
        return try objectName("HEAD")
    }

    /// The full object name `revision` resolves to.
    package func objectName(_ revision: String) throws -> ObjectName {
        ObjectName(try git("rev-parse", revision))
    }

    struct FixtureError: Error, CustomStringConvertible {
        let command: String
        let stderr: String
        var description: String { "git \(command): \(stderr)" }
    }
}

/// Keeps the user's git configuration out of every test: fixtures and the engine read one generated global config and no system config.
/// The engine passes `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_NOSYSTEM` through to git, so setting them for the test process covers both.
package enum TestGitEnvironment {
    package static let gitPath = GitRunner.defaultGitPath()
    static let isolation: Set<String> = ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM"]

    private static let configured: Void = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = directory.appendingPathComponent("gitconfig")
        // Clones in tests commit too and need an identity; local submodules are refused by default since git 2.38.
        let contents = """
        [user]
        \tname = Fixture
        \temail = fixture@example.com
        [init]
        \tdefaultBranch = main
        [commit]
        \tgpgsign = false
        [tag]
        \tgpgsign = false
        [protocol "file"]
        \tallow = always

        """
        try? contents.write(to: config, atomically: true, encoding: .utf8)
        setenv("GIT_CONFIG_GLOBAL", config.path, 1)
        setenv("GIT_CONFIG_NOSYSTEM", "1", 1)
    }()

    static func isolate() {
        _ = configured
    }
}

/// What a fixture passes to git as one argument.
package protocol FixtureArgument: CustomStringConvertible {}
extension String: FixtureArgument {}
extension ObjectName: FixtureArgument {}
extension Ref: FixtureArgument {}
extension Revision: FixtureArgument {}
