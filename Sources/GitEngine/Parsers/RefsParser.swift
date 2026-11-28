import Foundation

/// Parses `git for-each-ref` output in the format produced by `formatArgument`.
public enum RefsParser {
    /// `--format=` argument: refname, objecttype, objectname, peeled objectname (`*objectname`), HEAD marker, upstream, upstream track (`[ahead 1, behind 2]`), peeled objecttype.
    public static var formatArgument: String {
        let fields = ["%(refname)", "%(objecttype)", "%(objectname)", "%(*objectname)", "%(HEAD)", "%(upstream)", "%(upstream:track)", "%(*objecttype)"]
        return "--format=" + fields.joined(separator: "%1f") + "%1e"
    }

    public static func parse(_ data: Data) throws -> [Ref] {
        var refs: [Ref] = []
        for fields in FieldRecords.parse(data) {
            guard fields.count == 8 else { continue }
            let fullName = fields[0]
            guard !fullName.isEmpty else { continue }
            let peeled = fields[3]
            let (kind, name) = classify(fullName)
            // A tag of a tree or a blob is in no history; as a tip it would never be found among the loaded commits and force a full reload every refresh.
            let type = peeled.isEmpty ? fields[1] : fields[7]
            if kind == .tag, type != "commit" { continue }
            let (ahead, behind) = parseTrack(fields[6])
            refs.append(Ref(
                fullName: RefName(fullName),
                name: name,
                kind: kind,
                target: ObjectName(peeled.isEmpty ? fields[2] : peeled),
                isHead: fields[4] == "*",
                upstream: fields[5].isEmpty ? nil : RefName(fields[5]),
                ahead: ahead,
                behind: behind
            ))
        }
        return refs
    }

    static func classify(_ fullName: String) -> (RefKind, String) {
        if let name = strip(fullName, "refs/heads/") { return (.localBranch, name) }
        if let name = strip(fullName, "refs/remotes/") {
            let remote = name.split(separator: "/", maxSplits: 1).first.map(String.init) ?? name
            return (.remoteBranch(remote: RemoteName(remote)), name)
        }
        if let name = strip(fullName, "refs/tags/") { return (.tag, name) }
        if fullName == "refs/stash" { return (.stash, "stash") }
        return (.other, fullName)
    }

    private static func strip(_ value: String, _ prefix: String) -> String? {
        value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : nil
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
