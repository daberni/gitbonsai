import Foundation
import Synchronization

/// The merge tools the app has open, so the file list leaves out the copies `git mergetool` writes next to the conflicted file while it runs.
/// git names them `<name>_BASE_<pid><.ext>` (also `_LOCAL_`, `_REMOTE_`, `_BACKUP_`), where pid is that of the git-mergetool script; it runs in the process group of the git the app started, which tells this run's files from leftovers of others. With `mergetool.writeToTemp` they go to a temporary folder and nothing needs hiding.
enum MergeToolRuns {
    struct Run: Hashable {
        let repositoryPath: String
        let file: String
    }

    private static let groups = Mutex<[Run: pid_t]>([:])

    static func begin(_ run: Run, group: pid_t) {
        groups.withLock { $0[run] = group }
    }

    static func end(_ run: Run) {
        _ = groups.withLock { $0.removeValue(forKey: run) }
    }

    static func hidingTemporaryFiles(in status: RepositoryStatus, repositoryPath: String) -> RepositoryStatus {
        let running = groups.withLock { $0.filter { $0.key.repositoryPath == repositoryPath } }
        guard !running.isEmpty else { return status }
        let entries = status.entries.filter { entry in
            guard entry.isUntracked else { return true }
            return !running.contains { run, group in isTemporaryFile(entry.path, of: run.file, group: group) }
        }
        return RepositoryStatus(branch: status.branch, entries: entries)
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
