import AppKit
import GitEngine

/// The sheets a use case asks through: each is built from the question and run on the tab's window once it is shown.
extension ActionPrompter {
    func askNewBranch(_ question: NewBranchQuestion) async -> NewBranchRequest? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        let picker = RefPicker(worktree: question.worktree)
        picker.setCatalog(question.catalog, selection: question.selection)
        let form = NewBranchViewController(repository: question.repository, purpose: question.purpose, existingBranches: question.existingBranches, picker: picker, defaultPath: question.defaultPath)
        return await NewBranchSheet(form: form).run(on: window)
    }

    func askRebaseTodo(_ question: RebaseTodoQuestion) async -> RebasePlan? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        let picker = RebaseBasePicker(base: question.base, target: question.target, catalog: question.catalog, worktree: question.worktree, note: question.note)
        picker.changeBase = question.changeBase
        let sheet = InteractiveRebaseSheet(model: question.model, basePicker: picker, columnStore: ColumnStore(persistence: persistence))
        sheet.publishedHint = question.publishedHint
        return await sheet.run(on: window)
    }

    func askRemote(_ question: RemoteQuestion) async -> RemoteRequest? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        return await RemoteSheet(question).run(on: window)
    }

    func askDeletion(_ deletion: BranchDeletion) async -> [BranchDeletion.Target]? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        return await DeleteEverywhereSheet.ask(deletion, on: window)
    }
}
