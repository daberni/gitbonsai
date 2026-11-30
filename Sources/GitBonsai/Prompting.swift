import Foundation
import GitEngine

/// How a repository tab asks and tells the user: forms, confirmations, save locations, reports of failed git commands, toasts and the way to the conflicts.
/// One implementation per tab, shared by all its controllers.
@MainActor
protocol Prompting: AnyObject, Sendable {
    func ask(_ form: ActionForm) async -> ActionForm.Values?
    /// The button pressed, or no choice when the question was dismissed or the tab closed first.
    func confirm<Choice>(_ confirmation: Confirmation<Choice>) async -> Confirmation<Choice>.Answer
    /// The new branch or worktree to create, or nil when the sheet was cancelled.
    func askNewBranch(_ question: NewBranchQuestion) async -> NewBranchRequest?
    /// The plan as the sheet left `question.model`, or nil when it was cancelled.
    func askRebaseTodo(_ question: RebaseTodoQuestion) async -> RebasePlan?
    func askRemote(_ question: RemoteQuestion) async -> RemoteRequest?
    /// The refs left checked of those `deletion` lists, or nil when cancelled.
    func askDeletion(_ deletion: BranchDeletion) async -> [BranchDeletion.Target]?
    func saveLocation(title: LocalizedStringResource, suggestedName: String) async -> URL?
    /// Says what went wrong, as a toast or a sheet; `report` fills in the defaults.
    func reportFailure(_ error: Error, title: LocalizedStringResource, summary: LocalizedStringResource?, actions: [FailureAction])
    /// Selects the working directory, where the conflicted files are listed.
    func showConflicts()
    func showSheet(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, actions: [FailureAction])
    func toast(_ text: RefString, action: ToastAction?)
    /// The toast action that shows the working directory with its conflicts.
    var showConflictsAction: ToastAction { get }
}

extension Prompting {
    /// Runs `perform` once the question is confirmed, without waiting for the answer.
    func confirm(_ confirmation: Confirmation<Bool>, then perform: @escaping () -> Void) {
        Task {
            if await confirm(confirmation).isConfirmed { perform() }
        }
    }

    func report(_ error: Error, title: LocalizedStringResource, summary: LocalizedStringResource? = nil, actions: [FailureAction] = []) {
        reportFailure(error, title: title, summary: summary, actions: actions)
    }

    func toast(_ text: RefString) {
        toast(text, action: nil)
    }

    /// Reports a failure, or, when the command stopped on conflicts, says so in a toast with their number and selects the working directory with the conflicted files.
    /// `stop` names what stopped; without it, the operation git is in the middle of names it. An operation still in progress also shows in the banner.
    func reportUnlessStopped(_ error: Error, title: LocalizedStringResource, stop: ConflictStop? = nil, actions: [FailureAction], in worktree: Worktree) async {
        guard (error as? GitError)?.stoppedOnConflict == true else {
            report(error, title: title, actions: actions)
            return
        }
        let count = (try? await worktree.status())?.conflicted.count ?? 0
        let operation = await worktree.operationInProgress()
        let text = (stop ?? operation.map { .operation($0.kind) }).map { RefString($0.title(count: count)) } ?? RefString(title)
        toast(text, action: showConflictsAction)
        showConflicts()
    }

    /// Changes set aside for a command conflicted when they came back: a toast with the number of conflicted files, and the working directory shows them; the stash named `stash` stays.
    func reportConflictingReturn(of stash: String, in worktree: Worktree) async {
        let count = (try? await worktree.status())?.conflicted.count ?? 0
        toast(RefString(ConflictStop.carriedChanges(stash: stash).title(count: count)), action: showConflictsAction)
        showConflicts()
    }
}
