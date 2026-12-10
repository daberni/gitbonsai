import Foundation
import GitBonsaiCore
import GitEngine

extension InteractiveRebaseUseCase.Blocker {
    /// Why a rebase step on a commit is not offered.
    var reason: String {
        switch self {
        case .merge: String(localized: "rebase.disabled.merge", defaultValue: "A merge lies in between", bundle: .module)
        case .root: String(localized: "rebase.disabled.root", defaultValue: "The repository’s first commit has no parent", bundle: .module)
        case .nothingAbove: String(localized: "rebase.disabled.nothingAbove", defaultValue: "Nothing lies above this commit", bundle: .module)
        case .operationInProgress(let kind): CommandRules.Blocker.operationInProgress(kind).reason.text
        case .topmost: String(localized: "rebase.disabled.topmost", defaultValue: "Already the topmost commit", bundle: .module)
        case .belowNotLoaded: String(localized: "rebase.disabled.belowNotLoaded", defaultValue: "The commit below is not loaded", bundle: .module)
        case .onlyRootBelow: String(localized: "rebase.disabled.onlyRootBelow", defaultValue: "Only the repository’s first commit lies below", bundle: .module)
        case .offLine(let branch): String(localized: "rebase.disabled.notOnLine", defaultValue: "Not on the line of \(branch?.shortName ?? "HEAD")", bundle: .module, comment: "Tooltip of a disabled rebase entry: the commit is not on the first-parent line of this branch.")
        }
    }
}
