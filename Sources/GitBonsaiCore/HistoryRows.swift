import Foundation
import GitEngine
import GraphLayout

/// The history table's content: commits, their graph rows and row kinds side by side, with the working directory row on top while there are uncommitted changes.
package struct HistoryRows {
    /// What a row shows, which decides how its node is drawn and what can be done with it.
    package enum Kind: Sendable { case commit, merge, stash, wip }

    package static let wipID = ObjectName("WIP")

    private(set) var commits: [Commit] = []
    private(set) var rows: [GraphRow] = []
    private(set) var kinds: [HistoryRows.Kind] = []
    /// Position among the real commits. The working directory row is not counted, so these stay valid when that row moves.
    private var commitIndexByID: [ObjectName: Int] = [:]
    private(set) var workingDirectory: WorkingDirectoryRow?

    /// Where the working directory row sits in the row arrays.
    var wipRow: Int? { workingDirectory == nil ? nil : 0 }

    /// The real commits, without the working directory row.
    var commitCount: Int { commits.count - (wipRow == nil ? 0 : 1) }

    func rowIndex(of commitID: ObjectName) -> Int? {
        if commitID == Self.wipID { return wipRow }
        guard let index = commitIndexByID[commitID] else { return nil }
        if let wipRow, index >= wipRow { return index + 1 }
        return index
    }

    /// Appends a batch below the loaded rows and returns the row range it took.
    mutating func append(_ newCommits: [Commit], rows newRows: [GraphRow], kinds newKinds: [HistoryRows.Kind]) -> Range<Int> {
        let range = commits.count..<(commits.count + newCommits.count)
        let firstCommitIndex = commits.count - (wipRow == nil ? 0 : 1)
        for (offset, commit) in newCommits.enumerated() { commitIndexByID[commit.id] = firstCommitIndex + offset }
        commits.append(contentsOf: newCommits)
        rows.append(contentsOf: newRows)
        kinds.append(contentsOf: newKinds)
        return range
    }

    /// Drops commits that left the history; their rows have to be laid out again afterwards. Only valid without the working directory row.
    mutating func remove(_ commitIDs: Set<ObjectName>) {
        let kept = commits.indices.filter { !commitIDs.contains(commits[$0].id) }
        commits = kept.map { commits[$0] }
        rows = kept.map { rows[$0] }
        kinds = kept.map { kinds[$0] }
        commitIndexByID = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.id, $0) })
    }

    /// Puts the commits into git's `order`; their rows have to be laid out again afterwards. Only valid without the working directory row.
    mutating func reorder(as order: [ObjectName]) {
        let positions = HistoryRefresh.positions(of: commits.map(\.id), as: order)
        commits = positions.map { commits[$0] }
        rows = positions.map { rows[$0] }
        kinds = positions.map { kinds[$0] }
        commitIndexByID = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.id, $0) })
    }

    /// Replaces the graph rows with another layout of the same commits. Only valid without the working directory row.
    mutating func replaceRows(_ newRows: [GraphRow]) {
        rows = newRows
    }

    /// Puts the working directory row on top when HEAD is loaded, or right away when HEAD is a branch without commits (`head` nil). Returns whether it is there afterwards.
    @discardableResult
    mutating func insertWorkingDirectoryRow(head: ObjectName?) -> Bool {
        guard workingDirectory == nil else { return true }
        if let head {
            guard let index = commitIndexByID[head], index < rows.count else { return false }
            workingDirectory = WorkingDirectoryRow.insert(id: Self.wipID, into: &rows, headIndex: index)
        } else {
            workingDirectory = WorkingDirectoryRow.insertOnUnbornHead(id: Self.wipID, into: &rows)
        }
        let now = Date()
        commits.insert(Commit(id: Self.wipID, parents: head.map { [$0] } ?? [], authorName: "", authorEmail: "", authorDate: now, committerName: "", committerEmail: "", committerDate: now, message: ""), at: 0)
        kinds.insert(.wip, at: 0)
        return true
    }

    mutating func removeWorkingDirectoryRow() {
        guard let workingDirectory else { return }
        workingDirectory.remove(from: &rows)
        commits.remove(at: 0)
        kinds.remove(at: 0)
        self.workingDirectory = nil
    }

    /// Walks parents from HEAD over the loaded commits. Linear in the history size.
    func reachable(from head: ObjectName) -> Set<ObjectName> {
        var parentsByID: [ObjectName: [ObjectName]] = [:]
        parentsByID.reserveCapacity(commits.count)
        for commit in commits { parentsByID[commit.id] = commit.parents }
        var seen: Set<ObjectName> = [head, Self.wipID]
        var stack = [head]
        while let id = stack.popLast() {
            for parent in parentsByID[id] ?? [] where seen.insert(parent).inserted { stack.append(parent) }
        }
        return seen
    }
}
