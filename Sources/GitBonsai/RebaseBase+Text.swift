import Foundation
import GitBonsaiCore
import GitEngine

extension RebaseBase.Reason {
    /// "without feature/a": what a rebase from a detected base leaves behind, in the base picker and in what the one-click rebase tells.
    var leftOut: RefString {
        switch self {
        case .branch(let name): RefString(LocalizedStringResource("rebase.onto.withoutBranch", defaultValue: "without \(name.pill)", bundle: .module))
        case .squashed(let commit): RefString(LocalizedStringResource("rebase.onto.withoutSquashed", defaultValue: "without those squashed in \(commit.pill)", bundle: .module))
        case .forkPoint(let ref): RefString(LocalizedStringResource("rebase.onto.withoutForkPoint", defaultValue: "without the old ones from \(ref.pill)", bundle: .module))
        }
    }
}

extension RefCatalog.Item.Note {
    /// Why the base picker offers the commit, before its subject.
    var text: String {
        switch self {
        case .mergeBase: String(localized: "rebase.base.mergeBase", defaultValue: "merge base", bundle: .module, comment: "Why the base picker offers a commit: it is the merge base.")
        case .leavesOut(let reason): reason.leftOut.plain
        case .onTarget(let ref): InteractiveRebaseUseCase.Model.targetName(ref).plain
        }
    }
}
