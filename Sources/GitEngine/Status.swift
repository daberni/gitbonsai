import Foundation

/// One side (index or worktree) of a `git status --porcelain=v2` entry.
public enum FileState: Character, Sendable, Hashable {
    case unmodified = "."
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case copied = "C"
    case typeChanged = "T"
    case unmerged = "U"
}

public enum ConflictKind: Sendable, Hashable {
    case bothModified
    case bothAdded
    case bothDeleted
    case addedByUs
    case addedByThem
    case deletedByUs
    case deletedByThem
}

public struct StatusEntry: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    /// Set for renames and copies: the path before the rename.
    public let originalPath: String?
    public let indexState: FileState
    public let worktreeState: FileState
    public let isUntracked: Bool
    public let isIgnored: Bool
    public let conflict: ConflictKind?
    public let isSubmodule: Bool
    /// The path is still unmerged, but its conflict is resolved in the working tree, by an editor, a merge tool or rerere; git only needs the file staged.
    public internal(set) var isResolved = false

    public init(path: String, originalPath: String?, indexState: FileState, worktreeState: FileState, isUntracked: Bool, isIgnored: Bool, conflict: ConflictKind?, isSubmodule: Bool) {
        self.path = path
        self.originalPath = originalPath
        self.indexState = indexState
        self.worktreeState = worktreeState
        self.isUntracked = isUntracked
        self.isIgnored = isIgnored
        self.conflict = conflict
        self.isSubmodule = isSubmodule
    }

    fileprivate var isStaged: Bool { indexState != .unmodified && conflict == nil && !isUntracked }
    fileprivate var hasWorktreeChanges: Bool { worktreeState != .unmodified || isUntracked }
}

public struct RepositoryStatus: Sendable, Hashable {
    /// What the worktree has checked out; nil only when git reports neither a branch nor a commit. The branch's upstream and counts come with the ref listing.
    public let head: Worktree.Head?
    public let entries: [StatusEntry]

    public init(head: Worktree.Head?, entries: [StatusEntry]) {
        self.head = head
        self.entries = entries
    }

    public var staged: [StatusEntry] { entries.filter(\.isStaged) }
    public var unstaged: [StatusEntry] { entries.filter { $0.hasWorktreeChanges && $0.conflict == nil } }
    /// Every unmerged path, which git needs staged before it continues or commits: the open conflicts and the resolved ones.
    public var conflicted: [StatusEntry] { entries.filter { $0.conflict != nil } }
    public var openConflicts: [StatusEntry] { conflicted.filter { !$0.isResolved } }
    public var resolvedConflicts: [StatusEntry] { conflicted.filter(\.isResolved) }
    public var hasConflicts: Bool { !conflicted.isEmpty }
}
