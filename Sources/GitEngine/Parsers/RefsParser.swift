import Foundation

/// Parses `git for-each-ref` output in the format produced by `formatArgument` into a `RefListing`.
enum RefsParser {
    /// `--format=` argument: refname, objecttype, objectname, peeled objectname (`*objectname`), upstream, upstream track (`[ahead 1, behind 2]`), peeled objecttype, creator date and subject, the date and subject of the commit an annotated tag points to, and the upstream's remote and its ref there.
    private static let fields = ["%(refname)", "%(objecttype)", "%(objectname)", "%(*objectname)", "%(upstream)", "%(upstream:track)", "%(*objecttype)", "%(creatordate:unix)", "%(contents:subject)", "%(*committerdate:unix)", "%(*subject)", "%(upstream:remotename)", "%(upstream:remoteref)"]
    static var formatArgument: String { FieldRecords.formatArgument(fields, terminator: "%00") }

    /// `remotes` are the configured remotes; a remote-tracking branch belongs to the longest one its name starts with, since a remote name may contain `/`.
    static func parse(_ data: Data, remotes: [Remote]) -> RefListing {
        var listing = RefListing()
        for fields in FieldRecords.parse(data, fieldCount: Self.fields.count) {
            guard !fields[0].isEmpty else { continue }
            let ref = Ref(parsed: fields[0])
            switch ref.kind {
            case .branch:
                // A branch that follows another local branch (remote `.`) has no upstream on a remote.
                let upstream: Upstream? = if !fields[11].isEmpty, fields[11] != ".", fields[12].hasPrefix("refs/heads/") { Upstream(remote: remote(named: fields[11], among: remotes), branch: Ref(parsed: fields[12])) } else { nil }
                // git reports nothing for a branch even with its upstream.
                let (ahead, behind) = upstream != nil && fields[5].isEmpty ? (0, 0) : parseTrack(fields[5])
                listing.branches.append(Branch(ref: ref, commit: ObjectName(fields[2]), upstream: upstream, ahead: ahead, behind: behind))
                listing.commitSummaries[ref] = summary(ObjectName(fields[2]), date: fields[7], subject: fields[8])
            case .remoteTrackingBranch:
                let branch = RemoteTrackingBranch(ref: ref, commit: ObjectName(fields[2]), remote: remote(of: ref, among: remotes))
                // `<remote>/HEAD` is the remote's alias for its default branch, not a branch of its own.
                guard branch.branchOnRemote.branchName != "HEAD" else { continue }
                listing.remoteTrackingBranches.append(branch)
                listing.commitSummaries[ref] = summary(ObjectName(fields[2]), date: fields[7], subject: fields[8])
            case .tag:
                let isAnnotated = fields[1] == "tag"
                let type = isAnnotated ? fields[6] : fields[1]
                // A tag of a tree or a blob is in no history; as a tip it would never be found among the loaded commits and force a full reload every refresh.
                guard type == "commit" else {
                    listing.otherTags[ref] = ObjectName(fields[2])
                    continue
                }
                let commit = ObjectName(isAnnotated ? fields[3] : fields[2])
                listing.tags.append(Tag(ref: ref, object: ObjectName(fields[2]), commit: commit, isAnnotated: isAnnotated, date: Date(timeIntervalSince1970: TimeInterval(fields[7]) ?? 0), subject: fields[8]))
                listing.commitSummaries[ref] = isAnnotated ? summary(commit, date: fields[9], subject: fields[10]) : summary(commit, date: fields[7], subject: fields[8])
            case .other:
                break
            }
        }
        return listing
    }

    private static func summary(_ commit: ObjectName, date: String, subject: String) -> CommitSummary {
        CommitSummary(id: commit, date: Date(timeIntervalSince1970: TimeInterval(date) ?? 0), subject: subject)
    }

    /// The listed remote of that name, with its URL, or one known by name only.
    private static func remote(named name: String, among remotes: [Remote]) -> Remote {
        remotes.first { $0.name == name } ?? Remote(name)
    }

    /// The configured remote a remote-tracking branch belongs to; one of a remote that is no longer configured takes its first path segment.
    private static func remote(of ref: Ref, among remotes: [Remote]) -> Remote {
        let name = ref.shortName
        if let known = remotes.filter({ name.hasPrefix($0.name + "/") }).max(by: { $0.name.count < $1.name.count }) { return known }
        return Remote(String(name.prefix { $0 != "/" }))
    }

    /// Parses `[ahead 1, behind 2]`, `[ahead 1]`, `[behind 2]`, `[gone]` or empty. Gone upstreams report nil counts.
    static func parseTrack(_ track: String) -> (Int?, Int?) {
        guard track.hasPrefix("["), track.hasSuffix("]") else { return (nil, nil) }
        let inner = track.dropFirst().dropLast()
        if inner == "gone" { return (nil, nil) }
        var ahead = 0
        var behind = 0
        for part in inner.split(separator: ",") {
            let words = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard words.count == 2, let count = Int(words[1]) else { continue }
            if words[0] == "ahead" { ahead = count }
            if words[0] == "behind" { behind = count }
        }
        return (ahead, behind)
    }
}
