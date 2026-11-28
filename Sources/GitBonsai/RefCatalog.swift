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
            case localBranch(isHead: Bool)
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
    /// Only the remote-tracking branches of `refs`, for upstream and push target pickers.
    static func remoteBranches(_ refs: RefListing) -> RefCatalog {
        RefCatalog(refs: RefListing(remoteTrackingBranches: refs.remoteTrackingBranches, commitSummaries: refs.commitSummaries), current: [])
    }

    /// Every branch, remote-tracking branch without the symbolic `<remote>/HEAD`, and tag of `refs` with its commit; `leavingOut` drops refs a picker must not offer, such as the branch being rebased.
    init(refs: RefListing, current: [Item], leavingOut: Set<Ref> = []) {
        self.current = current
        var locals: [Item] = []
        var remotes: [Remote: [Item]] = [:]
        var tags: [(Item, Date)] = []
        let headBranch = current.lazy.compactMap { if case .head(let branch) = $0.kind { branch } else { nil } }.first
        for ref in refs.refs where !leavingOut.contains(ref) {
            guard let commit = refs.commitSummaries[ref] else { continue }
            let name = ref.shortName
            switch ref.kind {
            case .branch:
                locals.append(Item(kind: .localBranch(isHead: ref == headBranch), title: name, revision: Revision(name), ref: ref, commit: commit))
            case .remoteTrackingBranch:
                guard let remote = refs.remoteTrackingBranch(ref)?.remote, !name.hasSuffix("/HEAD") else { continue }
                remotes[remote, default: []].append(Item(kind: .remoteBranch(remote: remote), title: name, revision: Revision(name), ref: ref, commit: commit))
            case .tag:
                tags.append((Item(kind: .tag, title: name, revision: Revision(name), ref: ref, commit: commit), commit.date))
            case .other:
                break
            }
        }
        let byName: (Item, Item) -> Bool = { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        self.locals = locals.sorted(by: byName)
        self.remotes = remotes.keys.sorted { lhs, rhs in lhs.name == "origin" || (rhs.name != "origin" && lhs < rhs) }.map { ($0, remotes[$0]!.sorted(by: byName)) }
        self.tags = tags.sorted { $0.1 > $1.1 }.map(\.0)
    }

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
