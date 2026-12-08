import Foundation

/// How the working tree differs from one commit: tracked files with staged and unstaged changes together, and the untracked files `git diff` leaves out.
public struct WorkingTreeComparison: Sendable, Equatable {
    /// `git diff <commit>`, renames detected.
    public let tracked: [ChangedFile]
    /// Untracked files that are not ignored, each listed as added.
    public let untracked: [ChangedFile]

    public init(tracked: [ChangedFile], untracked: [ChangedFile]) {
        self.tracked = tracked
        self.untracked = untracked
    }
}

extension Worktree {
    /// Everything that differs between `commit` and the working tree, uncommitted changes included: `git diff <commit>` compares the working tree with the commit, and untracked files are read with `git ls-files --others`.
    /// The diff of one of these files is `DiffSource.workingTree(base:)`.
    public func workingTreeComparison(with commit: ObjectName) async throws -> WorkingTreeComparison {
        var nameOptions = Repository.countOptions
        nameOptions.output = .nameStatus
        async let names = runner.runRefreshingIndex(["diff"] + nameOptions.arguments + [commit.rawValue])
        async let stats = runner.runRefreshingIndex(["diff"] + Repository.countOptions.arguments + [commit.rawValue])
        async let others = runner.run(["ls-files", "--others", "--exclude-standard", "-z"])
        let counted = DiffParser.parseNumstat(try await stats.stdout)
        let tracked = Repository.parseNameStatus(try await names.stdout).map { file in
            var file = file
            file.stat = counted[file.path]
            return file
        }
        let untracked = Self.nulSeparated(try await others.stdout).map { ChangedFile(path: $0, originalPath: nil, state: .added, stat: addedLineCount(of: $0)) }
        return WorkingTreeComparison(tracked: tracked, untracked: untracked)
    }

    /// The line counts of untracked files, all added, read from the files without a git call; binary files and files too large to read just for a count are left out.
    public func untrackedStats(_ paths: [String]) -> [String: DiffStat] {
        var stats: [String: DiffStat] = [:]
        for relativePath in paths {
            stats[relativePath] = addedLineCount(of: relativePath)
        }
        return stats
    }

    /// The lines of an untracked text file, all added; nil for binary content, as `--numstat` reports it, and for files too large to read just for a count.
    private func addedLineCount(of relativePath: String) -> DiffStat? {
        let url = URL(fileURLWithPath: path.string).appendingPathComponent(relativePath)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue <= Self.untrackedCountLimit else { return nil }
        guard let data = try? Data(contentsOf: url), !data.contains(0) else { return nil }
        let newlines = data.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        let lines = newlines + (data.last.map { $0 == UInt8(ascii: "\n") ? 0 : 1 } ?? 0)
        return DiffStat(added: lines, removed: 0)
    }

    private static let untrackedCountLimit = 4 << 20

    static func nulSeparated(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
    }
}
