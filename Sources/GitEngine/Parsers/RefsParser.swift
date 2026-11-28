import Foundation

/// Parses `git for-each-ref` output in the format produced by `formatArgument` into a `RefListing`.
public enum RefsParser {
    /// `--format=` argument: refname, objecttype, objectname, peeled objectname (`*objectname`), upstream, upstream track (`[ahead 1, behind 2]`), peeled objecttype, creator date and subject.
    public static var formatArgument: String {
        let fields = ["%(refname)", "%(objecttype)", "%(objectname)", "%(*objectname)", "%(upstream)", "%(upstream:track)", "%(*objecttype)", "%(creatordate:unix)", "%(contents:subject)"]
        return "--format=" + fields.joined(separator: "%1f") + "%1e"
    }

    public static func parse(_ data: Data) -> RefListing {
        var listing = RefListing()
        for fields in FieldRecords.parse(data) {
            guard fields.count == 9, !fields[0].isEmpty else { continue }
            let ref = Ref(fields[0])
            if ref.isLocalBranch {
                let (ahead, behind) = parseTrack(fields[5])
                listing.branches.append(Branch(ref: ref, commit: ObjectName(fields[2]), upstream: fields[4].isEmpty ? nil : Ref(fields[4]), ahead: ahead, behind: behind))
            } else if ref.isRemoteBranch {
                let remote = ref.shortName.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ref.shortName
                listing.remoteTrackingBranches.append(RemoteTrackingBranch(ref: ref, commit: ObjectName(fields[2]), remote: RemoteName(remote)))
            } else if ref.isTag {
                // A tag of a tree or a blob is in no history; as a tip it would never be found among the loaded commits and force a full reload every refresh.
                let isAnnotated = fields[1] == "tag"
                let type = isAnnotated ? fields[6] : fields[1]
                let commit = isAnnotated ? fields[3] : fields[2]
                guard type == "commit", !commit.isEmpty else { continue }
                listing.tags.append(Tag(ref: ref, commitID: ObjectName(commit), isAnnotated: isAnnotated, date: Date(timeIntervalSince1970: TimeInterval(fields[7]) ?? 0), subject: fields[8]))
            }
        }
        return listing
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
