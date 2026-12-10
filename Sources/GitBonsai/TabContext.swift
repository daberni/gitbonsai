import GitBonsaiCore
import GitEngine

/// Dependencies shared by one repository tab: the repository context, app, lifecycle and toast.
@MainActor
final class TabContext {
    let app: AppContext
    var repositoryContext: RepositoryContext { model.loader.repositoryContext }
    let lifecycle: TabLifecycle
    let toast: Toast

    let model: RepositoryViewModel
    /// The one way to ask and tell the user in this tab.
    let prompter: any Prompting
    var settings: AppSettings { app.settings }

    /// `prompter` replaces the window's questions, for tests that answer them in code.
    init(app: AppContext, model: RepositoryViewModel, prompter injected: (any Prompting)? = nil) {
        self.app = app
        let lifecycle = TabLifecycle(viewModel: model)
        self.lifecycle = lifecycle
        let toast = Toast()
        self.toast = toast
        prompter = injected ?? ActionPrompter(lifecycle: lifecycle, toast: toast, pasteboard: app.pasteboard)
        self.model = model
    }
}
