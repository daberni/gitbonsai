import Foundation
import GitEngine

/// The app's words for a failed git command: one sentence of what happened, with git's own output kept as details.
extension Error {
    /// One sentence of what went wrong.
    var summaryText: RefString { (self as? GitError)?.summary ?? RefString(verbatim: localizedDescription) }
    /// Git's own message where git failed, else what the system says.
    var detailsText: String { (self as? GitError)?.details ?? localizedDescription }
}

extension GitError {
    /// "Commit 11f8174 “Add an ETP tab” could not be applied.", the commit as a pill; the subject is prose and keeps its quotes.
    var summary: RefString {
        let resource: LocalizedStringResource
        switch kind {
        case let .couldNotApply(commit, subject) where subject.isEmpty: resource = LocalizedStringResource("failure.reason.couldNotApply", defaultValue: "Commit \(Pill.abbreviatedCommit(commit)) could not be applied.", bundle: .module)
        case let .couldNotApply(commit, subject): resource = LocalizedStringResource("failure.reason.couldNotApplySubject", defaultValue: "Commit \(Pill.abbreviatedCommit(commit)) “\(subject)” could not be applied.", bundle: .module)
        case let .couldNotRevert(commit, subject) where subject.isEmpty: resource = LocalizedStringResource("failure.reason.couldNotRevert", defaultValue: "Commit \(Pill.abbreviatedCommit(commit)) could not be reverted.", bundle: .module)
        case let .couldNotRevert(commit, subject): resource = LocalizedStringResource("failure.reason.couldNotRevertSubject", defaultValue: "Commit \(Pill.abbreviatedCommit(commit)) “\(subject)” could not be reverted.", bundle: .module)
        case let .conflicts(paths) where paths.count > Self.shownPaths: resource = LocalizedStringResource("failure.reason.conflictsMore", defaultValue: "Conflicts in \(Self.listed(paths)) and \(paths.count - Self.shownPaths) more.", bundle: .module)
        case let .conflicts(paths): resource = LocalizedStringResource("failure.reason.conflicts", defaultValue: "Conflicts in \(Self.listed(paths)).", bundle: .module)
        case let .localChangesInTheWay(paths) where paths.isEmpty: resource = LocalizedStringResource("failure.reason.localChanges", defaultValue: "Local changes would be overwritten.", bundle: .module)
        case let .localChangesInTheWay(paths) where paths.count > Self.shownPaths: resource = LocalizedStringResource("failure.reason.localChangesPathsMore", defaultValue: "Local changes would be overwritten: \(Self.listed(paths)) and \(paths.count - Self.shownPaths) more.", bundle: .module)
        case let .localChangesInTheWay(paths): resource = LocalizedStringResource("failure.reason.localChangesPaths", defaultValue: "Local changes would be overwritten: \(Self.listed(paths)).", bundle: .module)
        case .uncommittedChanges: resource = LocalizedStringResource("failure.reason.uncommittedChanges", defaultValue: "Uncommitted changes are in the way; commit or stash them first.", bundle: .module)
        case .emptyStep: resource = LocalizedStringResource("failure.reason.emptyStep", defaultValue: "The step is empty; there is nothing to commit.", bundle: .module)
        case .refMoved(let ref): resource = LocalizedStringResource("failure.reason.refMoved", defaultValue: "\(ref.pill) has moved in the meantime and was left as it is.", bundle: .module)
        case .unreachable: resource = LocalizedStringResource("failure.reason.unreachable", defaultValue: "The server cannot be reached; check the network and the remote URL.", bundle: .module)
        case .authenticationFailed: resource = LocalizedStringResource("failure.reason.authenticationFailed", defaultValue: "Sign-in failed. Store the credentials in the credential helper or add the SSH key to the SSH agent.", bundle: .module)
        // A failure without a sentence of its own, and refusals the app answers by asking or retrying: when one reaches the user, git's words say it.
        case .message, .unmergedBranch, .dirtyWorktree, .tagAlreadyExists, .rejectedNonFastForward, .staleLease, .divergedPull, .missingStash, .indexNotRestorable, .unbornBranch, .notARepository, .timedOut:
            let text = GitError.Kind.firstMessage(of: stderr)
            guard text.isEmpty else { return RefString(verbatim: text.prefix(1).uppercased() + text.dropFirst()) }
            resource = LocalizedStringResource("failure.reason.exitCode", defaultValue: "git reports an error (exit code \(Int(exitCode))).", bundle: .module)
        }
        return RefString(resource)
    }

    /// git's output as a terminal shows it, or nil when it wrote nothing.
    var details: String? {
        let text = visibleText
        return text.isEmpty ? nil : text
    }

    /// Longer lists name the first few paths and count the rest.
    private static let shownPaths = 3

    private static func listed(_ paths: [String]) -> String {
        Pill.paths(Array(paths.prefix(shownPaths)), separator: ", ")
    }
}
