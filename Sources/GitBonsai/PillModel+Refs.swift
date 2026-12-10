import Foundation
import GitBonsaiCore
import GitEngine
import Hosting

extension PillModel {
    /// A local branch and its same-named remote branches share one label. The first glyph says where the branch stands: checked out in a worktree (its bonsai, after a check for this tab's own) or just local.
    /// A detached HEAD has no branch to carry that mark, so the commit gets a "HEAD" label of its own in front of its other labels; another worktree's detached HEAD gets a label with that worktree's folder name and bonsai.
    /// `commit` is nil for the working directory row, which carries no other worktree's HEAD. A branch pill carries the pull request of its local branch, else of its first remote branch that has one.
    static func pills(for refs: [Ref], in listing: RefListing, checkedOut: Ref?, snapshot: RepositorySnapshot?, current: Worktree?, at commit: ObjectName?, detachedHead: Bool, pullRequest: (Ref) -> PullRequest? = { _ in nil }) -> [PillModel] {
        var order: [String] = []
        var local: [String: Ref] = [:]
        var remotes: [String: [Ref]] = [:]
        var others: [PillModel] = []
        for ref in refs {
            if ref.kind == .branch {
                if local[ref.shortName] == nil, remotes[ref.shortName] == nil { order.append(ref.shortName) }
                local[ref.shortName] = ref
            } else if let remote = listing.remoteTrackingBranch(ref) {
                let base = remote.branchOnRemote.shortName
                if local[base] == nil, remotes[base] == nil { order.append(base) }
                remotes[base, default: []].append(ref)
            } else if ref.kind == .tag {
                others.append(PillModel(name: ref.shortName, glyphs: [.tag], isHead: false, ref: .tag(ref.shortName)))
            }
        }
        let branches = order.map { name -> PillModel in
            var glyphs: [Glyph] = []
            if let ref = local[name] {
                if ref == checkedOut { glyphs += [.check, .localBranch(checkedOutIn: current)] }
                else { glyphs.append(.localBranch(checkedOutIn: snapshot?.worktreesByBranch[ref])) }
            }
            glyphs += Array(repeating: Glyph.cloud, count: remotes[name]?.count ?? 0)
            let found = ([local[name]].compactMap { $0 } + (remotes[name] ?? [])).lazy.compactMap(pullRequest).first
            return PillModel(name: name, glyphs: glyphs, isHead: local[name] != nil && local[name] == checkedOut, ref: .branch(name), pullRequest: found)
        }
        // The pill list is drawn right to left, so the most important label comes first.
        let head = detachedHead ? [PillModel(name: "HEAD", glyphs: [.check, current.map(Glyph.worktree) ?? .localBranch], isHead: true, ref: .detachedHead)] : []
        let detachedWorktrees = (commit.flatMap { snapshot?.detachedWorktrees[$0] } ?? []).filter { $0.path != current?.path }.map { PillModel(name: $0.path.name, glyphs: [Glyph.worktree($0)], isHead: false, ref: .worktree($0.path)) }
        return head + branches.sorted { $0.isHead && !$1.isHead } + detachedWorktrees + others
    }
}
