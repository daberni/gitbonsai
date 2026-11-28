import Foundation

/// Parses `git for-each-ref` output in the format produced by `formatArgument` into a `RefListing`.
public enum RefsParser {
    /// `--format=` argument: refname, objecttype, objectname, peeled objectname (`*objectname`), upstream, upstream track (`[ahead 1, behind 2]`), peeled objecttype, creator date and subject, and the date and subject of the commit an annotated tag points to.
    public static var formatArgument: String {
        let fields = ["%(refname)", "%(objecttype)", "%(objectname)", "%(*objectname)", "%(upstream)", "%(upstream:track)", "%(*objecttype)", "%(creatordate:unix)", "%(contents:subject)", "%(*committerdate:unix)", "%(*subject)"]
        return "--format=" + fields.joined(separator: "%1f") + "%1e"
    }

    /// `remotes` are the configured remotes; a remote-tracking branch belongs to the longest one its name starts with, since a remote name may contain `/`.
    public static func parse(_ data: Data, remotes: [RemoteName]) -> RefListing {
        var listing = RefListing()
        for fields in FieldRecords.parse(data) {
            guard fields.count == 11, !fields[0].isEmpty else { continue }
            let ref = Ref(parsed: fields[0])
            switch ref.kind {
            case .branch:
                let (ahead, behind) = parseTrack(fields[5])
                listing.branches.append(Branch(ref: ref, commit: ObjectName(fields[2]), upstream: fields[4].isEmpty ? nil : Ref(parsed: fields[4]), ahead: ahead, behind: behind))
                listing.commitSummaries[ref] = summary(ObjectName(fields[2]), date: fields[7], subject: fields[8])
            case .remoteTrackingBranch:
                listing.remoteTrackingBranches.append(RemoteTrackingBranch(ref: ref, commit: ObjectName(fields[2]), remote: remote(of: ref, among: remotes)))
                listing.commitSummaries[ref] = summary(ObjectName(fields[2]), date: fields[7], subject: fields[8])
            case .tag:
                // A tag of a tree or a blob is in no history; as a tip it would never be found among the loaded commits and force a full reload every refresh.
                let isAnnotated = fields[1] == "tag"
                let type = isAnnotated ? fields[6] : fields[1]
                let commit = isAnnotated ? fields[3] : fields[2]
                guard type == "commit", !commit.isEmpty else { continue }
                listing.tags.append(Tag(ref: ref, commitID: ObjectName(commit), isAnnotated: isAnnotated, date: Date(timeIntervalSince1970: TimeInterval(fields[7]) ?? 0), subject: fields[8]))
                listing.commitSummaries[ref] = isAnnotated ? summary(ObjectName(commit), date: fields[9], subject: fields[10]) : summary(ObjectName(commit), date: fields[7], subject: fields[8])
            case .other:
                break
            }
        }
        return listing
    }

    private static func summary(_ commit: ObjectName, date: String, subject: String) -> CommitSummary {
        CommitSummary(sha: commit, date: Date(timeIntervalSince1970: TimeInterval(date) ?? 0), subject: subject)
    }

    /// The configured remote a remote-tracking branch belongs to; one of a remote that is no longer configured takes its first path segment.
    static func remote(of ref: Ref, among remotes: [RemoteName]) -> RemoteName {
        let name = ref.shortName
        if let known = remotes.filter({ name.hasPrefix($0.rawValue + "/") }).max(by: { $0.rawValue.count < $1.rawValue.count }) { return known }
        return RemoteName(String(name.prefix { $0 != "/" }))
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
