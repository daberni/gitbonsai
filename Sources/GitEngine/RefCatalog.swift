import Foundation

/// What a ref picker offers, in sections: the current position, local branches, remote branches per remote, tags, and a commit a typed SHA names.
/// Filtering keeps the order and drops sections without a match.
public struct RefCatalog: Sendable {
    public enum Section: Sendable, Hashable {
        case current
        case local
        case remote(RemoteName)
        case tags
        case commit
    }

    public struct Item: Sendable, Hashable, Identifiable {
        public enum Kind: Sendable, Hashable {
            /// HEAD, on `branch` or detached when nil.
            case head(branch: RefName?)
            case commit
            case localBranch(isHead: Bool)
            case remoteBranch(remote: RemoteName)
            case tag
        }

        public let kind: Kind
        /// The name a row shows: a branch or tag name, or the short SHA of a commit.
        public let title: String
        /// What git is given for it.
        public let revision: Revision
        /// The branch or tag it stands for; nil for HEAD and commits.
        public let ref: RefName?
        public let commit: CommitSummary
        /// Why a commit is offered, such as "Merge-Base"; shown and searched next to its subject.
        public let note: String?

        public var id: String { "\(kind)|\(revision)" }

        public init(kind: Kind, title: String, revision: Revision, ref: RefName? = nil, commit: CommitSummary, note: String? = nil) {
            self.kind = kind
            self.title = title
            self.revision = revision
            self.ref = ref
            self.commit = commit
            self.note = note
        }

        public static func head(branch: RefName?, commit: CommitSummary) -> Item {
            Item(kind: .head(branch: branch), title: branch?.shortName ?? commit.shortID, revision: "HEAD", commit: commit)
        }

        public static func commit(_ commit: CommitSummary, note: String? = nil) -> Item {
            Item(kind: .commit, title: commit.shortID, revision: commit.sha.revision, commit: commit, note: note)
        }
    }

    /// An item with the ranges of its title that the query matched.
    public struct Match: Sendable, Hashable {
        public let item: Item
        public let titleRanges: [NSRange]
    }

    public struct Group: Sendable, Hashable {
        public let section: Section
        public let matches: [Match]
    }

    private let current: [Item]
    private let locals: [Item]
    private let remotes: [(remote: RemoteName, items: [Item])]
    private let tags: [Item]

    /// `current` comes first as given: HEAD, then for example the commit selected in the history.
    /// Only the remote branches of `tips`, without the symbolic `<remote>/HEAD`, for upstream and push target pickers.
    public static func remoteBranches(_ tips: [RefTip]) -> RefCatalog {
        RefCatalog(tips: tips.filter { tip in
            guard case .remoteBranch = tip.kind else { return false }
            return !tip.name.hasSuffix("/HEAD")
        }, current: [])
    }

    public init(tips: [RefTip], current: [Item]) {
        self.current = current
        var locals: [Item] = []
        var remotes: [RemoteName: [Item]] = [:]
        var tags: [(Item, Date)] = []
        let headBranch = current.lazy.compactMap { if case .head(let branch) = $0.kind { branch } else { nil } }.first
        for tip in tips {
            switch tip.kind {
            case .localBranch:
                locals.append(Item(kind: .localBranch(isHead: tip.fullName == headBranch), title: tip.name, revision: Revision(tip.name), ref: tip.fullName, commit: tip.commit))
            case .remoteBranch(let remote):
                remotes[remote, default: []].append(Item(kind: .remoteBranch(remote: remote), title: tip.name, revision: Revision(tip.name), ref: tip.fullName, commit: tip.commit))
            case .tag:
                tags.append((Item(kind: .tag, title: tip.name, revision: Revision(tip.name), ref: tip.fullName, commit: tip.commit), tip.commit.date))
            case .stash, .other:
                break
            }
        }
        let byName: (Item, Item) -> Bool = { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        self.locals = locals.sorted(by: byName)
        self.remotes = remotes.keys.sorted { lhs, rhs in lhs.rawValue == "origin" || (rhs.rawValue != "origin" && lhs < rhs) }.map { ($0, remotes[$0]!.sorted(by: byName)) }
        self.tags = tags.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// The groups whose items match `query`; `resolved` is the commit the query names as a revision, offered in its own group.
    public func groups(matching query: String, resolved: CommitSummary? = nil) -> [Group] {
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
    public func item(titled query: String) -> Item? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (current + locals + remotes.flatMap(\.items) + tags).first { $0.title == text }
    }

    /// Whether `query` could name a commit by its SHA-1 or SHA-256, so it is worth asking git.
    public static func looksLikeSHA(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (CommitSearch.minimumSHAPrefix...64).contains(text.utf8.count) && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// A title match highlights every occurrence; HEAD also matches "head", and every item matches a prefix of its SHA, both without highlight.
    private static func match(_ item: Item, _ text: String) -> Match? {
        guard !text.isEmpty else { return Match(item: item, titleRanges: []) }
        let ranges = item.title.caseInsensitiveOccurrences(of: text)
        if !ranges.isEmpty { return Match(item: item, titleRanges: ranges) }
        if case .head = item.kind, "HEAD".range(of: text, options: .caseInsensitive) != nil { return Match(item: item, titleRanges: []) }
        if looksLikeSHA(text), item.commit.sha.rawValue.hasPrefix(text.lowercased()) { return Match(item: item, titleRanges: []) }
        if case .commit = item.kind, ([item.commit.subject] + [item.note].compactMap { $0 }).contains(where: { $0.range(of: text, options: .caseInsensitive) != nil }) { return Match(item: item, titleRanges: []) }
        return nil
    }

}
