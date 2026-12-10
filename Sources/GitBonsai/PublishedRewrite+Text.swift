import Foundation
import GitBonsaiCore

extension PublishedRewrite {
    var text: RefString {
        guard let upstream else { return RefString(LocalizedStringResource("commit.rewrite.alreadyOnUpstream", defaultValue: "\(count) commits are already on the upstream; push afterwards only with --force-with-lease", bundle: .module)) }
        return RefString(LocalizedStringResource("commit.rewrite.alreadyOnRemote", defaultValue: "\(count) commits are already on \(Pill(text: upstream, kind: .remoteBranch)); push afterwards only with --force-with-lease", bundle: .module))
    }
}
