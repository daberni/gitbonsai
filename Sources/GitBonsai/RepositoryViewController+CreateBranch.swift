import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController: CreateBranchDelegate, CreateWorktreeDelegate {
    func showBranchCreation(from start: CreationStart?) {
        if start == nil, CommandRules.newBranch(head: viewModel.state.headSHA) != nil { return }
        showBranchWorktreeSheet(.branch, from: start)
    }

    func showWorktreeCreation(from start: CreationStart?) {
        showBranchWorktreeSheet(.worktree, from: start)
    }

    func worktreeCreated(_ worktree: Worktree) {
        _ = onSwitchWorktree?(worktree)
    }

    private func showBranchWorktreeSheet(_ purpose: BranchWorktreeSheet.Question.Purpose, from start: CreationStart?) {
        guard !isShowingBranchWorktreeSheet else { return }
        isShowingBranchWorktreeSheet = true
        Task {
            defer { isShowingBranchWorktreeSheet = false }
            let question = await BranchWorktreeSheet.Question.read(for: purpose, start: start, state: viewModel.state)
            guard let window = await context.lifecycle.windowWhenShown() else { return }
            let picker = RefPicker(worktree: question.worktree)
            picker.setCatalog(question.catalog, selection: question.selection)
            let sheet = BranchWorktreeSheet(question: question, picker: picker, pasteboard: context.app.pasteboard)
            await sheet.run(on: window) { request in
                switch request {
                case let .createBranch(name, start, checkout): try await self.createBranch.run(name: name, start: start, checkout: checkout)
                case let .createWorktree(path, target): try await self.createWorktree.run(at: path, target: target)
                }
            }
        }
    }
}
