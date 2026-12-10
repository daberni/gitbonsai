import Foundation
import GitEngine

/// A plan that cannot be made is told in the app's words: it is a refusal of the app, and git has said nothing.
extension RebasePlanError: LocalizedError {

    public var errorDescription: String? {
        switch self {
        case .baseNotInHistory: String(localized: "rebase.error.baseNotInHistory", defaultValue: "The commit is not in the history of the current branch.", bundle: .module)
        case let .mergeInRange(commits):
            String(localized: "rebase.error.mergeBringsIn", defaultValue: "A merge between the commit and HEAD brings in commits the target does not have, which flattening it would replay: \(commits.map { "\($0.id.short) “\($0.subject)”" }.joined(separator: ", ")).", bundle: .module, comment: "The placeholder lists the commits as short SHA and subject.")
        case .nothingToRebase: String(localized: "rebase.error.nothingToRebase", defaultValue: "Nothing lies above this commit that could be rewritten.", bundle: .module)
        case .notOnCurrentBranch: String(localized: "rebase.error.notOnCurrentBranch", defaultValue: "The commit is not on the line of the current branch.", bundle: .module)
        case .rootCommit: String(localized: "rebase.error.rootCommit", defaultValue: "The repository’s first commit has no parent the rebase could start from.", bundle: .module)
        case .nothingAbove: String(localized: "rebase.error.nothingAbove", defaultValue: "No commit lies above this one to swap with.", bundle: .module)
        case .tooFewCommits: String(localized: "rebase.squash.error.tooFew", defaultValue: "Select at least two commits.", bundle: .module)
        case .notConsecutive: String(localized: "rebase.squash.error.notConsecutive", defaultValue: "Other commits lie between the selected ones.", bundle: .module)
        case .containsMerge: String(localized: "rebase.squash.error.merge", defaultValue: "A merge lies among or above the selected commits.", bundle: .module)
        case let .nothingToFoldInto(commit): String(localized: "rebase.error.nothingToFoldInto", defaultValue: "\(commit.shortID) has no commit above it to fold into.", bundle: .module)
        case let .emptyMessage(commit): String(localized: "rebase.error.emptyMessage", defaultValue: "The commit from \(commit.shortID) needs a message.", bundle: .module)
        }
    }
}
