import GitBonsaiCore
import AppKit
import GitEngine

/// Unsaved edits of a file hold back everything that would close its editor; what would close the tab or change its worktree also waits for undecided conflict decisions.
extension RepositoryViewController {
    /// Edits of a file, or conflict decisions not yet marked resolved, that closing the tab or another worktree would lose.
    var hasUnsavedWork: Bool { diff.editor?.hasUnsavedEdits == true || conflicts.hasUnsavedDecisions }

    /// Asks what becomes of all of it; true once nothing is left to lose.
    func settle() async -> Bool {
        if let editor = diff.editor, await !editor.settle() { return false }
        return await conflicts.settle()
    }

    /// Edits a file of the working directory over its diff, which opens first when it does not show yet.
    func edit(_ file: FileSelection) {
        if let editor = diff.editor, editor.selection == file { view.window?.makeFirstResponder(editor.viewer.textView); return }
        if historyPane.current === diff.view, diff.model.files == [file] { return openEditor(for: file) }
        openFiles([file]) { [weak self] in self?.openEditor(for: file) }
    }

    /// Reads the file and opens it over its diff, unless another one shows by then.
    private func openEditor(for file: FileSelection) {
        Task { [weak self, editFile, context] in
            do {
                let content = try await editFile.open(file.path)
                guard let self, diff.model.files == [file], diff.editor == nil else { return }
                let editor = FileEditor(content, selection: file, diff: diff.files.first?.diff, useCase: editFile, prompter: context.prompter)
                editor.onSaved = { [weak self] in self?.filesDidChange() }
                editor.onClosed = { [weak self] in self?.editorClosed() }
                keepEditedFile(true)
                diff.show(editor)
            } catch {
                context.prompter.report(error, title: LocalizedStringResource("failure.file.notEditable", defaultValue: "File cannot be edited", bundle: .module))
            }
        }
    }

    /// Runs `go` once no unsaved work is in the way.
    func leaveWorktree(then go: @escaping () -> Void) {
        leaveEditor { [weak self] in
            Task { if await self?.conflicts.settle() == true { go() } }
        }
    }

    /// Runs `go` once no unsaved edit is in the way; when the user goes on editing, the selections return to the edited file.
    func leaveEditor(then go: @escaping () -> Void) {
        guard let editor = diff.editor else { return go() }
        editor.leave(then: go) { [weak self] in self?.selectEditedFile() }
    }

    private func selectEditedFile() {
        guard let editor = diff.editor else { return }
        detail.files.selectedFiles = [editor.selection]
        // Only files of the working directory are edited.
        shownSelection = [HistoryRows.wipID]
        showWorkingDirectory()
        view.window?.makeFirstResponder(editor.viewer.textView)
    }

    /// Saving can leave the file, or the whole working directory, without changes; neither may give way to the next one under the caret.
    private func keepEditedFile(_ isKept: Bool) {
        detail.files.holdsSelection = isKept
        viewModel.state.history.keepsWorkingDirectoryRow = isKept
    }

    private func editorClosed() {
        keepEditedFile(false)
        Task { await viewModel.loader.refresh() }
    }
}
