import Foundation
import System
import Synchronization

/// The tools `git mergetool` knows, the one the user's global git config names for windowed use (`merge.guitool`), and running one on a conflicted file of a worktree.
/// `environment` lets tests point git at their own global config with `GIT_CONFIG_GLOBAL`.
public enum MergeTools {
    public static let guiToolKey = "merge.guitool"

    /// Built-in and user-defined tools, from `git mergetool --tool-help`.
    public static func all(gitPath: FilePath = GitRunner.defaultGitPath(), environment: [String: String] = [:]) async throws -> [MergeTool] {
        let result = try await runner(gitPath).run(["mergetool", "--tool-help"], environment: environment)
        return MergeToolParser.parseToolHelp(result.stdoutString)
    }

    /// `merge.guitool` of the global git config; nil when it is not set.
    public static func globalGuiTool(gitPath: FilePath = GitRunner.defaultGitPath(), environment: [String: String] = [:]) async throws -> String? {
        let result = try await runner(gitPath).run(["config", "--global", "--get", guiToolKey], environment: environment, accepting: [0, 1])
        let name = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Sets `merge.guitool` in the global git config, which `git mergetool --gui` reads in every repository that does not set its own.
    public static func setGlobalGuiTool(_ name: String, gitPath: FilePath = GitRunner.defaultGitPath(), environment: [String: String] = [:]) async throws {
        _ = try await runner(gitPath).runWithoutIndex(["config", "--global", guiToolKey, name], environment: environment)
    }

    /// The tool `git mergetool --gui` opens in `worktree`: `merge.guitool`, else `merge.tool`; nil when neither is set, as git would then guess from its built-in list. Read in the worktree, so a worktree's own config counts too.
    public static func name(in worktree: Worktree) async -> String? {
        for key in [guiToolKey, "merge.tool"] {
            guard let result = try? await worktree.runner.run(["config", "--get", key], accepting: [0, 1]) else { continue }
            let name = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// Runs the merge tool on one file and returns once it has closed: true when git took the result as resolved and staged it.
    /// `--gui` prefers `merge.guitool`, the tool for windowed use, as the app has no terminal for a tool like vimdiff.
    /// It runs outside the write queue, since the tool stays open for as long as the user needs; git stages the result itself.
    /// While the tool is open, `Worktree.status()` hides the copies git writes next to the file for it.
    /// git keeps a `<file>.orig` backup by default, which only clutters the working tree; an explicit `mergetool.keepBackup` of the user still applies.
    public static func run(for path: String, in worktree: Worktree) async throws -> Bool {
        let configured = try? await worktree.runner.run(["config", "--get", "mergetool.keepBackup"], accepting: [0, 1])
        let keepsBackupAsConfigured = configured?.exitCode == 0
        let backupOption = keepsBackupAsConfigured ? [] : ["-c", "mergetool.keepBackup=false"]
        let process = try await worktree.runner.start(backupOption + ["mergetool", "--gui", "--no-prompt", "--", path], accepting: [0, 1])
        let run = MergeToolRuns.Run(repositoryPath: worktree.path, file: path)
        MergeToolRuns.begin(run, group: process.processGroup)
        defer { MergeToolRuns.end(run) }
        let result = try await process.result()
        return result.exitCode == 0
    }

    private static func runner(_ gitPath: FilePath) -> GitRunner {
        GitRunner(repositoryPath: FilePath(NSTemporaryDirectory()), gitPath: gitPath)
    }
}

/// The merge tools the app has open, so the file list leaves out the copies `git mergetool` writes next to the conflicted file while it runs.
/// git names them `<name>_BASE_<pid><.ext>` (also `_LOCAL_`, `_REMOTE_`, `_BACKUP_`), where pid is that of the git-mergetool script; it runs in the process group of the git the app started, which tells this run's files from leftovers of others. With `mergetool.writeToTemp` they go to a temporary folder and nothing needs hiding.
enum MergeToolRuns {
    struct Run: Hashable {
        let repositoryPath: FilePath
        let file: String
    }

    private static let groups = Mutex<[Run: pid_t]>([:])

    static func begin(_ run: Run, group: pid_t) {
        groups.withLock { $0[run] = group }
    }

    static func end(_ run: Run) {
        _ = groups.withLock { $0.removeValue(forKey: run) }
    }

    static func hidingTemporaryFiles(in status: RepositoryStatus, repositoryPath: FilePath) -> RepositoryStatus {
        let running = groups.withLock { $0.filter { $0.key.repositoryPath == repositoryPath } }
        guard !running.isEmpty else { return status }
        let entries = status.entries.filter { entry in
            guard entry.isUntracked else { return true }
            return !running.contains { run, group in isTemporaryFile(entry.path, of: run.file, group: group) }
        }
        return RepositoryStatus(head: status.head, entries: entries)
    }

    static func isTemporaryFile(_ candidate: String, of file: String, group: pid_t) -> Bool {
        let name = (file as NSString).lastPathComponent
        // As git-mergetool: everything from the last dot of the name on, a leading dot included.
        let ext = name.lastIndex(of: ".").map { String(name[$0...]) } ?? ""
        let stem = String(file.dropLast(ext.count))
        guard candidate.hasPrefix(stem + "_"), candidate.hasSuffix(ext), candidate.count > stem.count + ext.count else { return false }
        let middle = candidate.dropFirst(stem.count + 1).dropLast(ext.count)
        for kind in ["BASE_", "LOCAL_", "REMOTE_", "BACKUP_", "LOCAL_LCONFL_", "REMOTE_RCONFL_"] where middle.hasPrefix(kind) {
            guard let pid = pid_t(middle.dropFirst(kind.count)), pid > 0 else { continue }
            return getpgid(pid) == group
        }
        return false
    }
}
