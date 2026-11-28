import Foundation

/// Parses `git for-each-ref` output in the format produced by `formatArgument` into branch and tag tips with their commit.
public enum RefTipsParser {
    /// `--format=` argument: refname, objectname, committer date and subject, each also peeled (`*`) for annotated tags.
    public static var formatArgument: String {
        let fields = ["%(refname)", "%(objectname)", "%(committerdate:unix)", "%(subject)", "%(*objectname)", "%(*committerdate:unix)", "%(*subject)"]
        return "--format=" + fields.joined(separator: "%1f") + "%1e"
    }

    /// Remote `HEAD` symrefs and tags of trees or blobs are left out: neither is a start point anyone picks.
    public static func parse(_ data: Data) -> [RefTip] {
        var tips: [RefTip] = []
        for fields in FieldRecords.parse(data) {
            guard fields.count == 7 else { continue }
            let isPeeled = !fields[4].isEmpty
            let sha = isPeeled ? fields[4] : fields[1]
            guard let seconds = TimeInterval(isPeeled ? fields[5] : fields[2]) else { continue }
            let ref = Ref(fields[0])
            guard ref.isLocalBranch || ref.isTag || (ref.isRemoteBranch && !ref.shortName.hasSuffix("/HEAD")) else { continue }
            let commit = CommitSummary(sha: ObjectName(sha), date: Date(timeIntervalSince1970: seconds), subject: isPeeled ? fields[6] : fields[3])
            tips.append(RefTip(ref: ref, commit: commit))
        }
        return tips
    }
}
