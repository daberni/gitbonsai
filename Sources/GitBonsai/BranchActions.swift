import System
import AppKit
import GitEngine

/// The context menu of a local or remote branch, in the sidebar and on its history pill, and running its actions.
@MainActor
final class BranchActions {
    private let runner: ActionRunner
    private let prompter: any Prompting
    /// The tab's window parents the "Delete everywhere" sheet.
    private let lifecycle: TabLifecycle
    private let pasteboard: Pasteboard
    private let checkout: (CheckoutTarget, _ worktreePath: FilePath?) -> Void
    private let pullUseCase: PullUseCase
    private let pushUseCase: PushUseCase
    private let fastForward: FastForwardUseCase
    private let rebaseOnto: RebaseOntoUseCase
    private let viewModel: RepositoryViewModel

    init(context: RepositoryContext, pull: PullUseCase, push: PushUseCase, fastForward: FastForwardUseCase, rebaseOnto: RebaseOntoUseCase, checkout: @escaping (CheckoutTarget, _ worktreePath: FilePath?) -> Void) {
        viewModel = context.model
        runner = context.runner
        prompter = context.prompter
        lifecycle = context.lifecycle
        pasteboard = context.app.pasteboard
        pullUseCase = pull
        pushUseCase = push
        self.fastForward = fastForward
        self.rebaseOnto = rebaseOnto
        self.checkout = checkout
    }

    /// The menu of a local or remote branch. In the history the commit section offers Copy SHA, Create Worktree… (preselecting the branch) and the rebase onto the commit instead.
    /// In the history a remote branch whose local branch of the same name sits on the same commit is shown with it; it keeps only what the local branch's entries do not cover: Delete Branches…, Pull and the copy group already reach it.
    func sections(for ref: Ref, in context: MenuContext) -> MenuSections {
        let inHistory = context.isHistory
        if ref.kind == .branch { return localSections(ref, inHistory: inHistory) }
        guard let tracking = viewModel.snapshot.refs.remoteTrackingBranch(ref) else { return MenuSections() }
        let (remote, branch, commit) = (tracking.remote, tracking.branchOnRemote, tracking.commit)
        let counterpart = inHistory && (viewModel.snapshot.refsByCommit[commit] ?? []).contains(branch)
        return remoteSections(ref, remote: remote, branch: branch, inHistory: inHistory, counterpart: counterpart)
    }

    // MARK: Menu

    /// Entries that would act on the branch itself through HEAD, or move the current branch onto itself, are left out for the checked-out branch.
    private func localSections(_ ref: Ref, inHistory: Bool) -> MenuSections {
        let name = ref
        let checkedOutIn = viewModel.snapshot.worktreesByBranch[ref]
        let worktree = checkedOutIn != viewModel.worktree ? checkedOutIn : nil
        var sections = MenuSections()
        sections.integrate = [viewModel.snapshot.refs.commit(of: ref).flatMap { fastForward.entry(to: .ref(ref, at: $0)) }?.movingHead, fastForward.toHeadEntry(for: ref)].compactMap { $0 }
        if !viewModel.isCheckedOut(ref) {
            let title: LocalizedStringResource = worktree.map { worktree -> LocalizedStringResource in LocalizedStringResource("worktree.action.switchTo", defaultValue: "Switch to Worktree \(worktree.pill)", bundle: .module) } ?? LocalizedStringResource("checkout.action.branch", defaultValue: "Checkout \(name.pill)", bundle: .module)
            sections.goThere.append(MenuEntry(title) { [weak self] in self?.checkout(.localBranch(name), worktree?.path) }.movingHead)
            sections.integrate += integrateItems(ref, inHistory: inHistory)
            if !inHistory, canCreateWorktree(for: ref) {
                sections.create.append(MenuEntry(LocalizedStringResource("commit.menu.createWorktree", defaultValue: "Create Worktree…", bundle: .module)) { [weak self] in self?.createWorktree(for: name) })
            }
        }
        sections.sync = [pullUseCase.entry(for: ref)?.movingHead, pushUseCase.entry(for: ref)].compactMap { $0 }
        sections.change = [
            MenuEntry(LocalizedStringResource("branch.menu.rename", defaultValue: "Rename…", bundle: .module)) { [weak self] in self?.rename(name) },
            MenuEntry(viewModel.snapshot.refs.branch(ref)?.upstream == nil ? LocalizedStringResource("branch.menu.setUpstream", defaultValue: "Set Upstream…", bundle: .module) : LocalizedStringResource("branch.menu.changeUpstream", defaultValue: "Change Upstream…", bundle: .module)) { [weak self] in self?.setUpstream(of: ref) },
        ]
        sections.copy = copyItems(ref, sha: !inHistory)
        if !viewModel.isCheckedOut(ref) {
            // Deleting asks only for a branch with commits found nowhere else or one checked out in another worktree; only then the entry ends in an ellipsis.
            let asks = worktree != nil || viewModel.snapshot.refs.commit(of: ref).map { !viewModel.history.isReachableFromHead($0) } ?? true
            let title: LocalizedStringResource = asks ? LocalizedStringResource("branch.menu.deleteAsking", defaultValue: "Delete \(name.pill)…", bundle: .module) : LocalizedStringResource("branch.menu.delete", defaultValue: "Delete \(name.pill)", bundle: .module)
            sections.remove.append(MenuEntry(title) { [weak self] in self?.delete(name, worktree: worktree) })
            if worktree == nil, hasRemoteCounterpart(ref) { sections.remove.append(deleteEverywhereItem(name)) }
        }
        return sections
    }

    /// Merge and Rebase of the current branch onto a branch that has commits it lacks. Nothing when HEAD already contains the branch, and nothing beyond the fast-forward when the branch contains HEAD.
    /// The rebase is the history's one-click rebase onto the branch's tip; in the history the commit section offers it.
    private func integrateItems(_ ref: Ref, inHistory: Bool) -> [MenuEntry] {
        guard let current = viewModel.currentBranch, let commit = viewModel.snapshot.refs.commit(of: ref), !fastForward.canFastForwardCurrent(to: commit), !viewModel.history.isReachableFromHead(commit) else { return [] }
        let name = ref
        let isRemote = ref.kind != .branch
        let mergeTitle: LocalizedStringResource = isRemote ? LocalizedStringResource("branch.menu.mergeRemote", defaultValue: "Merge \(name.pill) into \(current.pill)", bundle: .module) : LocalizedStringResource("branch.menu.merge", defaultValue: "Merge \(name.pill) into \(current.pill)", bundle: .module)
        var items = [MenuEntry(mergeTitle) { [weak self] in self?.merge(name, into: current) }.movingHead]
        if !inHistory {
            let rebaseTitle: LocalizedStringResource = isRemote ? LocalizedStringResource("branch.menu.rebaseRemote", defaultValue: "Rebase \(current.pill) onto \(name.pill)", bundle: .module) : LocalizedStringResource("branch.menu.rebase", defaultValue: "Rebase \(current.pill) onto \(name.pill)", bundle: .module)
            items.append(MenuEntry(rebaseTitle) { [weak self] in self?.rebaseOnto.rebase(current, onto: ref) }.movingHead)
        }
        return items
    }

    /// Checking out a remote branch goes to the local branch of the same name, which is created to track it when there is none.
    /// A local branch following this remote branch is offered a pull from it.
    private func remoteSections(_ ref: Ref, remote: Remote, branch: Ref, inHistory: Bool, counterpart: Bool) -> MenuSections {
        let local = viewModel.snapshot.refs.branch(branch)?.ref
        var sections = MenuSections()
        // Beside its local branch on the same commit, the local branch's own Checkout covers it.
        if local.map({ !viewModel.isCheckedOut($0) }) ?? true, !counterpart {
            let worktree = local.flatMap { viewModel.snapshot.worktreesByBranch[$0] }
            let target: CheckoutTarget = local == nil ? .remoteBranch(remote: remote, branch: branch) : .localBranch(branch)
            sections.goThere = [MenuEntry(LocalizedStringResource("checkout.action.branch", defaultValue: "Checkout \(branch.pill)", bundle: .module)) { [weak self] in self?.checkout(target, worktree?.path) }.movingHead]
        }
        sections.integrate = viewModel.snapshot.refs.commit(of: ref).flatMap { fastForward.entry(to: .ref(ref, at: $0)) }.map { [$0.movingHead] } ?? []
        guard !counterpart else { return sections }
        sections.integrate += integrateItems(ref, inHistory: inHistory)
        sections.sync = viewModel.snapshot.refs.branches.filter { $0.upstream?.trackingBranch == ref }.compactMap { pullUseCase.entry(for: $0.ref)?.movingHead }
        sections.copy = copyItems(ref, sha: !inHistory)
        sections.remove = [MenuEntry(LocalizedStringResource("branch.menu.deleteAsking", defaultValue: "Delete \(ref.pill)…", bundle: .module)) { [weak self] in self?.deleteRemote(branch, on: remote) }]
        return sections
    }

    /// A local branch checked out nowhere can get a worktree of its own.
    func canCreateWorktree(for ref: Ref) -> Bool {
        ref.kind == .branch && !viewModel.isCheckedOut(ref) && viewModel.snapshot.worktreesByBranch[ref] == nil
    }

    /// A remote-tracking branch exists for the branch's upstream or under its name on any remote, as `branchDeletion(of:)` collects them; an upstream that is gone does not count.
    private func hasRemoteCounterpart(_ ref: Ref) -> Bool {
        viewModel.snapshot.refs.remoteTrackingBranches.contains { candidate in
            candidate.ref == viewModel.snapshot.refs.branch(ref)?.upstream?.trackingBranch || candidate.ref == .remoteBranch(ref.shortName, on: candidate.remote)
        }
    }

    func deleteEverywhereItem(_ name: Ref) -> MenuEntry {
        MenuEntry(LocalizedStringResource("branch.menu.deleteBranches", defaultValue: "Delete Branches…", bundle: .module)) { [weak self] in self?.deleteEverywhere(name) }
    }

    /// "Copy <branch>" copies the ref's own name, also where remotes have a branch of the same name.
    private func copyItems(_ ref: Ref, sha: Bool) -> [MenuEntry] {
        let name = MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy \(RefMenus.pillName(of: ref))", bundle: .module)) { [pasteboard] in pasteboard.copy(ref.shortName) }
        guard sha, let commit = viewModel.snapshot.refs.commit(of: ref) else { return [name] }
        return [name, .copySHA(commit, to: pasteboard)]
    }

    // MARK: Actions

    /// git words the merge commit after the name it is given, so the branch goes in by its short name.
    private func merge(_ name: Ref, into current: Ref) {
        Task { await runner.perform(failure: LocalizedStringResource("failure.merge.failed", defaultValue: "Merge failed", bundle: .module), conflict: .operation(.merge), note: "git merge", focus: .followHead, undo: .head) { try await $0.merge(Revision(name.shortName)) } }
    }

    private func rename(_ name: Ref) {
        let form = ActionForm(title: LocalizedStringResource("branch.rename.title", defaultValue: "Rename \(name.pill)", bundle: .module), confirm: LocalizedStringResource("branch.rename.confirm", defaultValue: "Rename", bundle: .module))
        form.addField(key: "name", label: LocalizedStringResource("branch.rename.newName", defaultValue: "New name", bundle: .module), value: name.shortName)
        Task {
            guard let values = await prompter.ask(form), let newName = values.value("name").map(Ref.localBranch), newName != name else { return }
            await runner.perform(failure: LocalizedStringResource("failure.branch.notRenamed", defaultValue: "Branch not renamed", bundle: .module), note: "git branch -m") { try await $0.repository.renameBranch(name, to: newName) }
        }
    }

    /// A remote branch from the picker becomes the upstream; with an upstream set, a checkbox removes it instead.
    private func setUpstream(of ref: Ref) {
        let name = ref
        let repository = viewModel.repository
        let form = ActionForm(title: LocalizedStringResource("branch.upstream.title", defaultValue: "Upstream of \(name.pill)", bundle: .module), confirm: LocalizedStringResource("common.apply", defaultValue: "Apply", bundle: .module))
        Task {
            let refs = (try? await repository.refListing()) ?? RefListing()
            let catalog = RefCatalog.remoteBranches(refs)
            let suggested = viewModel.snapshot.refs.branch(ref)?.upstream?.trackingBranch.shortName ?? catalog.groups(matching: "").flatMap(\.matches).map(\.item.title).first { $0.hasSuffix("/" + ref.shortName) } ?? ""
            form.addRefPicker(key: "upstream", label: LocalizedStringResource("branch.upstream.remoteBranch", defaultValue: "Remote branch", bundle: .module), worktree: viewModel.worktree, catalog: catalog, selection: catalog.item(titled: suggested))
            if viewModel.snapshot.refs.branch(ref)?.upstream != nil { form.addCheckbox(LocalizedStringResource("branch.upstream.remove", defaultValue: "Remove upstream", bundle: .module), checked: false) }
            guard let values = await prompter.ask(form) else { return }
            let chosen = values.value("upstream")
            let upstream = values.isChecked ? nil : viewModel.snapshot.refs.remoteTrackingBranches.first { $0.name == chosen }?.ref
            guard upstream != viewModel.snapshot.refs.branch(ref)?.upstream?.trackingBranch else { return }
            await runner.perform(failure: LocalizedStringResource("failure.upstream.notSet", defaultValue: "Upstream not set", bundle: .module), note: upstream == nil ? "git branch --unset-upstream" : "git branch --set-upstream-to") { try await $0.repository.setUpstream(of: name, to: upstream) }
        }
    }

    func createWorktree(for name: Ref) {
        let form = ActionForm(title: LocalizedStringResource("branch.createWorktree.title", defaultValue: "Create Worktree for \(name.pill)", bundle: .module), confirm: LocalizedStringResource("common.create", defaultValue: "Create", bundle: .module))
        form.addFolderField(key: "path", label: LocalizedStringResource("common.folder", defaultValue: "Folder", bundle: .module), value: viewModel.repository.mainWorktreePath.suffixed(name.shortName).string)
        Task {
            guard let values = await prompter.ask(form), let folder = values.value("path") else { return }
            let path = FilePath(expandingTilde: folder)
            await runner.perform(failure: LocalizedStringResource("failure.worktree.notCreated", defaultValue: "Worktree not created", bundle: .module), note: "git worktree add") { try await $0.repository.addWorktree(at: path, branch: name) }
        }
    }

    /// A branch checked out in another worktree can only go together with that worktree, which is asked for. A merged branch goes without asking and can be undone; an unmerged one asks first.
    private func delete(_ name: Ref, worktree: Worktree?) {
        Task {
            if let worktree {
                guard await runner.confirm(LocalizedStringResource("branch.deleteWithWorktree.title", defaultValue: "Delete Branch and Worktree?", bundle: .module), names: RefString(names: [name, worktree]), button: LocalizedStringResource("branch.deleteWithWorktree.confirm", defaultValue: "Delete Worktree and Branch", bundle: .module), destructive: true, style: .informational) else { return }
                guard await runner.removeWorktree(at: worktree.path) else { return }
            }
            await runner.deleteBranch(name)
        }
    }

    /// `branch` as the remote names it, `refs/heads/…`.
    private func deleteRemote(_ branch: Ref, on remote: Remote) {
        Task {
            guard await runner.confirm(LocalizedStringResource("branch.deleteRemote.title", defaultValue: "Delete Remote Branch?", bundle: .module), names: RefString(marked: Ref.remoteBranch(branch.shortName, on: remote).pill.marked), button: LocalizedStringResource("branch.deleteRemote.confirm", defaultValue: "Delete on Remote", bundle: .module), destructive: true, style: .informational) else { return }
            await runner.perform(failure: LocalizedStringResource("failure.branch.remoteNotDeleted", defaultValue: "Remote branch not deleted", bundle: .module), note: "git push --delete") { try await $0.repository.push(.delete(branch, remote: remote)) }
        }
    }

    /// The local branch and its counterparts on every remote, after a sheet that lists each with its commit and whether it holds commits found nowhere else.
    func deleteEverywhere(_ name: Ref) {
        Task {
            let deletion: BranchDeletion
            do {
                deletion = try await viewModel.repository.branchDeletion(of: name)
            } catch {
                return prompter.report(error, title: LocalizedStringResource("failure.branch.notDeleted", defaultValue: "Branch not deleted", bundle: .module))
            }
            guard let targets = await DeleteEverywhereSheet.ask(deletion, on: lifecycle), !targets.isEmpty else { return }
            let note = targets.map(\.commandLine).joined(separator: " && ")
            await runner.perform(failure: LocalizedStringResource("failure.branch.notAllDeleted", defaultValue: "Not all Branches deleted", bundle: .module), note: note) { try await $0.repository.delete(targets) }
        }
    }
}
