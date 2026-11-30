import AppKit
import GitEngine

/// The "New Branch" sheet of the Local header's plus and the toolbar's Branch button, and as "New Worktree" the sheet of the Worktrees header's plus: loads what the picker offers, shows the sheet and runs git with the answer.
@MainActor
final class CreateBranchUseCase {
    private let runner: ActionRunner
    private let prompter: any Prompting
    /// The tab's window parents the sheets this type builds itself.
    private let lifecycle: TabLifecycle
    private let viewModel: RepositoryViewModel
    /// The sheet while it is open.
    private(set) var sheet: NewBranchSheet?
    /// From the click until the sheet closes, including the reads before it appears, so a second click does not open a second sheet.
    private var isOpen = false


    init(context: RepositoryContext) {
        viewModel = context.model
        runner = context.runner
        prompter = context.prompter
        lifecycle = context.lifecycle
    }

    /// Where a new branch starts when the sheet opens: a commit selected in the history, or a ref from its menu.
    enum Start {
        case commit(Commit)
        case ref(String)
    }

    /// A commit start is offered under "Current" next to HEAD and preselected; a ref start preselects that ref; HEAD when nil.
    func show(start: Start? = nil, worktree: Bool = false) {
        guard !isOpen, let parent = lifecycle.window else { return }
        isOpen = true
        let repository = viewModel.repository
        Task {
            defer { isOpen = false }
            let refs = (try? await repository.refListing()) ?? RefListing()
            let headBranch = viewModel.currentBranch
            let headCommit = await viewModel.worktree.commitSummary(.head)
            var current: [RefCatalog.Item] = headCommit.map { [.head(branch: headBranch, commit: $0)] } ?? []
            var picked: RefCatalog.Item?
            if case .commit(let commit) = start {
                picked = .commit(CommitSummary(id: commit.id, date: commit.committerDate, subject: commit.subject))
                current.append(picked!)
            }
            let catalog = RefCatalog(refs: refs, current: current, worktreesByBranch: viewModel.snapshot.worktreesByBranch)
            if case .ref(let name) = start { picked = catalog.item(titled: name) }
            let existing = Set(refs.branches.map(\.name))
            let checkedOut = Set(viewModel.snapshot.worktrees.compactMap(\.worktree.branchName))
            let free = existing.subtracting(checkedOut)
            // A new worktree starts on the first branch it can check out as it is, otherwise on HEAD with a new branch.
            let firstFree = catalog.groups(matching: "").lazy.flatMap(\.matches).map(\.item).first { if case .localBranch = $0.kind { free.contains($0.revision.rawValue) } else { false } }
            let picker = RefPicker(worktree: viewModel.worktree)
            picker.setCatalog(catalog, selection: worktree ? firstFree ?? current.first : picked ?? current.first)
            let purpose: NewBranchViewController.Purpose = worktree ? .worktree(freeBranches: free) : .branch
            let form = NewBranchViewController(repository: repository, purpose: purpose, existingBranches: existing, picker: picker) { [repository] name in repository.mainWorktreePath.suffixed(name) }
            let sheet = NewBranchSheet(form: form)
            self.sheet = sheet
            let request = await sheet.run(on: parent)
            self.sheet = nil
            if let request { await create(request) }
        }
    }

    private func create(_ request: NewBranchRequest) async {
        let name = request.name
        let start = request.start
        switch request.follow {
        case .stay:
            await runner.perform(failure: LocalizedStringResource("failure.branch.notCreated", defaultValue: "Branch not created", bundle: .module), note: "git branch") { try await $0.repository.createBranch(.localBranch(name), at: start) }
        case .checkout:
            await runner.perform(failure: LocalizedStringResource("failure.branch.notCreated", defaultValue: "Branch not created", bundle: .module), note: "git switch -c") { let target = CheckoutTarget.newBranch(.localBranch(name), at: start); try await $0.checkout(target, stashMessage: target.stashMessage) }
        case .worktree(let path) where name.isEmpty:
            await runner.perform(failure: LocalizedStringResource("failure.worktree.notCreated", defaultValue: "Worktree not created", bundle: .module), note: "git worktree add") { try await $0.repository.addWorktree(at: path, branch: .localBranch(start.rawValue)) }
        case .worktree(let path):
            await runner.perform(failure: LocalizedStringResource("failure.worktree.notCreated", defaultValue: "Worktree not created", bundle: .module), note: "git worktree add -b") { try await $0.repository.addWorktree(at: path, revision: start, newBranch: .localBranch(name)) }
        }
    }
}
