import GitEngine

/// What exists once per open repository tab and its controllers share, created once per tab and passed to each of them: the tab's state and repository, the one way to ask and tell the user, the one runner of git writes, and the tab's lifecycle.
@MainActor
final class RepositoryContext {
    let app: AppContext
    /// The tab's state: history, refs, status, worktrees, stashes. Its controllers read it here; it is also what each action runs in, the `ActionContext` of `runner`.
    let model: RepositoryViewModel
    let lifecycle: TabLifecycle
    let toast: Toast
    let prompter: any Prompting
    private let actionPrompter: ActionPrompter?
    let runner: ActionRunner

    var repository: Repository { model.repository }
    /// The worktree the tab shows now; it changes when the tab moves to another worktree.
    var worktree: Worktree { model.worktree }

    /// Shows the working directory with its conflicts, where a toast about conflicts leads; the tab sets it once its parts exist.
    var onShowConflicts: (() -> Void)? {
        get { actionPrompter?.onShowConflicts }
        set { actionPrompter?.onShowConflicts = newValue }
    }
    var settings: AppSettings { app.settings }

    /// `prompter` replaces the window's questions, for tests that answer them in code.
    init(app: AppContext, model: RepositoryViewModel, prompter injected: (any Prompting)? = nil) {
        self.app = app
        self.model = model
        let viewModel = model
        let lifecycle = TabLifecycle(viewModel: viewModel)
        self.lifecycle = lifecycle
        let toast = Toast()
        self.toast = toast
        let windowPrompter = injected == nil ? ActionPrompter(lifecycle: lifecycle, toast: toast, pasteboard: app.pasteboard, persistence: app.persistence) : nil
        let prompter: any Prompting = injected ?? windowPrompter!
        self.prompter = prompter
        actionPrompter = windowPrompter
        runner = ActionRunner(context: model, prompter: prompter)
    }
}
