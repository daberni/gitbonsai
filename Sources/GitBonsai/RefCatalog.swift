import Foundation
import GitEngine
import GraphLayout

/// What a ref picker offers, in sections: the current position, local branches, remote branches per remote, tags, and a commit a typed SHA names.
/// Filtering keeps the order and drops sections without a match.
struct RefCatalog: Sendable {
    enum Section: Sendable, Hashable {
        case current
        case local
        case remote(Remote)
        case tags
        case commit
    }

    struct Item: Sendable, Hashable, Identifiable {
        enum Kind: Sendable, Hashable {
            /// HEAD, on `branch` or detached when nil.
            case head(branch: Ref?)
            case commit
            /// A local branch; `worktree` is the other worktree that has it checked out, if any.
            case localBranch(isHead: Bool, worktree: Worktree? = nil)
            case remoteBranch(remote: Remote)
            case tag
        }

        let kind: Kind
        /// The name a row shows: a branch or tag name, or the short SHA of a commit.
        let title: String
        /// What git is given for it.
        let revision: Revision
        /// The branch or tag it stands for; nil for HEAD and commits.
        let ref: Ref?
        let commit: CommitSummary
        /// Why a commit is offered, such as "Merge-Base"; shown and searched next to its subject.
        let note: String?

        var id: String { "\(kind)|\(revision)" }

        init(kind: Kind, title: String, revision: Revision, ref: Ref? = nil, commit: CommitSummary, note: String? = nil) {
            self.kind = kind
            self.title = title
            self.revision = revision
            self.ref = ref
            self.commit = commit
            self.note = note
        }

        static func head(branch: Ref?, commit: CommitSummary) -> Item {
            Item(kind: .head(branch: branch), title: branch?.shortName ?? commit.shortID, revision: "HEAD", commit: commit)
        }

        static func commit(_ commit: CommitSummary, note: String? = nil) -> Item {
            Item(kind: .commit, title: commit.shortID, revision: commit.id.revision, commit: commit, note: note)
        }
    }

    /// An item with the ranges of its title that the query matched.
    struct Match: Sendable, Hashable {
        let item: Item
        let titleRanges: [NSRange]
    }

    struct Group: Sendable, Hashable {
        let section: Section
        let matches: [Match]
    }

    private let current: [Item]
    private let locals: [Item]
    private let remotes: [(remote: Remote, items: [Item])]
    private let tags: [Item]

    /// `current` comes first as given: HEAD, then for example the commit selected in the history.
    /// The branches, remote-tracking branches without the symbolic `<remote>/HEAD`, and tags of `refs` follow with their commits, sorted once here; `leavingOut` drops refs a picker must not offer, such as the branch being rebased.
    /// `worktreesByBranch` names the worktree each branch is checked out in, so its row shows that worktree's glyph; the checked-out branch keeps its check.
    init(refs: RefListing, current: [Item], leavingOut: Set<Ref> = [], worktreesByBranch: [Ref: Worktree] = [:]) {
        self.init(refs: refs, current: current, leavingOut: leavingOut, worktreesByBranch: worktreesByBranch, remotesOnly: false)
    }

    /// Only the remote-tracking branches of `refs`, for upstream and push target pickers.
    static func remoteBranches(_ refs: RefListing) -> RefCatalog {
        RefCatalog(refs: refs, current: [], leavingOut: [], worktreesByBranch: [:], remotesOnly: true)
    }

    private init(refs: RefListing, current: [Item], leavingOut: Set<Ref>, worktreesByBranch: [Ref: Worktree], remotesOnly: Bool) {
        let headBranch = current.lazy.compactMap { if case .head(let branch) = $0.kind { branch } else { nil } }.first
        func item(_ ref: Ref, _ kind: Item.Kind) -> Item? {
            guard !leavingOut.contains(ref), let commit = refs.commitSummaries[ref] else { return nil }
            return Item(kind: kind, title: ref.shortName, revision: Revision(ref.shortName), ref: ref, commit: commit)
        }
        self.current = current
        locals = remotesOnly ? [] : refs.branches.compactMap { item($0.ref, .localBranch(isHead: $0.ref == headBranch, worktree: worktreesByBranch[$0.ref])) }.sorted(by: Self.byName)
        let byRemote = Dictionary(grouping: refs.remoteTrackingBranches.filter { !$0.name.hasSuffix("/HEAD") }, by: \.remote)
        remotes = byRemote.keys.sorted { lhs, rhs in lhs.name == "origin" || (rhs.name != "origin" && lhs < rhs) }.map { remote in
            (remote, byRemote[remote]!.compactMap { item($0.ref, .remoteBranch(remote: remote)) }.sorted(by: Self.byName))
        }
        tags = remotesOnly ? [] : refs.tags.compactMap { item($0.ref, .tag) }.sorted { $0.commit.date > $1.commit.date }
    }

    private static func byName(_ lhs: Item, _ rhs: Item) -> Bool { lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }

    /// The groups whose items match `query`; `resolved` is the commit the query names as a revision, offered in its own group.
    func groups(matching query: String, resolved: CommitSummary? = nil) -> [Group] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups: [Group] = []
        func add(_ section: Section, _ items: [Item]) {
            let matches = items.compactMap { Self.match($0, text) }
            if !matches.isEmpty { groups.append(Group(section: section, matches: matches)) }
        }
        add(.current, current)
        add(.local, locals)
        for (remote, items) in remotes { add(.remote(remote), items) }
        add(.tags, tags)
        if let resolved, !text.isEmpty { groups.append(Group(section: .commit, matches: [Match(item: .commit(resolved), titleRanges: [])])) }
        return groups
    }

    /// The item whose title is exactly `query`, ignoring surrounding whitespace.
    func item(titled query: String) -> Item? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (current + locals + remotes.flatMap(\.items) + tags).first { $0.title == text }
    }

    /// Whether `query` could name a commit by its SHA-1 or SHA-256, so it is worth asking git.
    static func looksLikeSHA(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (CommitSearch.minimumSHAPrefix...64).contains(text.utf8.count) && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// A title match highlights every occurrence; HEAD also matches "head", and every item matches a prefix of its SHA, both without highlight.
    private static func match(_ item: Item, _ text: String) -> Match? {
        guard !text.isEmpty else { return Match(item: item, titleRanges: []) }
        let ranges = item.title.caseInsensitiveOccurrences(of: text)
        if !ranges.isEmpty { return Match(item: item, titleRanges: ranges) }
        if case .head = item.kind, "HEAD".range(of: text, options: .caseInsensitive) != nil { return Match(item: item, titleRanges: []) }
        if looksLikeSHA(text), item.commit.id.rawValue.hasPrefix(text.lowercased()) { return Match(item: item, titleRanges: []) }
        if case .commit = item.kind, ([item.commit.subject] + [item.note].compactMap { $0 }).contains(where: { $0.range(of: text, options: .caseInsensitive) != nil }) { return Match(item: item, titleRanges: []) }
        return nil
    }

}
