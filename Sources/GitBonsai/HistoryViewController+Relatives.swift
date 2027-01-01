import GitBonsaiCore
import AppKit
import GitEngine

/// "Go to Parent" and "Go to Child": one relative selects it in the history, several open the command bar with a row for each.
extension HistoryViewController: CommandProvider {
    enum Relation { case parent, child }

    /// The commands the history builds alone; "Go to Ref…" also needs the sidebar and the checkout, so the tab builds it.
    func commands(_ state: CommandRules.State) -> [Command] {
        let commit = selectedHistoryCommit
        return [relativeCommand(.parent, of: commit), relativeCommand(.child, of: commit), compareCommand(commit, state: state)]
    }

    /// Selects the working directory together with `commit`, which shows their comparison.
    private func compareWithWorkingDirectory(_ commit: Commit) {
        guard let wipRow = viewModel.state.history.workingDirectoryRow, let row = viewModel.state.history.rowIndex(of: commit.id) else { return NSSound.beep() }
        select(rows: [wipRow, row], scrollTo: row)
    }

    func comparisonSections(for commit: Commit) -> MenuSections {
        guard viewModel.state.history.workingDirectoryRow != nil else { return MenuSections() }
        let entry = MenuEntry(LocalizedStringResource("commit.menu.compareWithWorkingDirectory", defaultValue: "Compare with Working Directory", bundle: .module)) { [weak self] in self?.compareWithWorkingDirectory(commit) }
        return MenuSections(copy: [entry])
    }

    /// Compares the selected commit with the working directory by selecting both rows.
    private func compareCommand(_ commit: Commit?, state: CommandRules.State) -> Command {
        Command(.compareWithWorkingDirectory, subtitle: commit?.shortID, blocker: CommandRules.compareWithWorkingDirectory(state, selectedCommit: commit?.id), action: .run { [weak self] in if let commit { self?.compareWithWorkingDirectory(commit) } })
    }

    /// The shortcut in the history (⌘↓ parent, ⌘↑ child).
    func goToRelative(_ relation: Relation, commandBar: CommandBarController?) {
        guard let commit = selectedHistoryCommit else { return NSSound.beep() }
        let command = relativeCommand(relation, of: commit)
        guard command.isEnabled else { return NSSound.beep() }
        switch command.action {
        case .run(let perform): perform()
        case .choose: if let window = view.window { commandBar?.open(in: window, commands: [command], step: command) }
        }
    }

    /// The commit of the single selected row; the working directory row is none.
    private var selectedHistoryCommit: Commit? {
        guard let selection = singleSelection, selection.kind != .wip else { return nil }
        return viewModel.state.history.commits[selection.row]
    }

    private func relativeCommand(_ relation: Relation, of commit: Commit?) -> Command {
        let found = commit.map { relatives(relation, of: $0) }
        let blocker = relation == .parent ? CommandRules.goToParent(parentCount: found?.count) : CommandRules.goToChild(childCount: found?.count)
        let spec: CommandSpec = relation == .parent ? .goToParent : .goToChild
        guard let found, found.count > 1 else {
            let target = found?.first?.id
            return Command(spec, subtitle: target?.short, blocker: blocker, action: .run { [weak self] in if let target { self?.show(target) } })
        }
        let placeholder: LocalizedStringResource
        if relation == .parent { placeholder = LocalizedStringResource("command.goToParent.placeholder", defaultValue: "Search Parents", bundle: .module) } else { placeholder = LocalizedStringResource("command.goToChild.placeholder", defaultValue: "Search Children", bundle: .module) }
        let context = String(localized: "common.commitCount", defaultValue: "\(found.count) commits", bundle: .module)
        return Command(spec, subtitle: context, blocker: blocker, action: .choose(placeholder: placeholder) { [weak self] in self?.relativeEntries(found, relation: relation) ?? [] })
    }

    /// Stash rows stand for their base only, as in the graph; children are the loaded commits, stashes and working directory left out.
    private func relatives(_ relation: Relation, of commit: Commit) -> [CommitRelatives.Relative] {
        switch relation {
        case .parent:
            let parents = CommitRelatives.parents(of: commit)
            return viewModel.state.snapshot.stashesByCommit[commit.id] == nil ? parents : Array(parents.prefix(1))
        case .child:
            let commits = zip(viewModel.state.history.commits, viewModel.state.history.kinds).filter { $0.1.isCommit }.map(\.0)
            return CommitRelatives.children(of: commit.id, in: commits)
        }
    }

    /// One row per relative: its subject, then short SHA, "first parent" and the branches pointing at it.
    private func relativeEntries(_ relatives: [CommitRelatives.Relative], relation: Relation) -> [Command] {
        relatives.map { relative in
            let commit = viewModel.state.history.rowIndex(of: relative.id).map { viewModel.state.history.commits[$0] }
            var parts = [relative.id.short]
            if relation == .parent, relative.isFirstParent { parts.append(String(localized: "command.goToParent.firstParent", defaultValue: "first parent", bundle: .module, comment: "Marks the parent a merge was made on in the Go to Parent list.")) }
            parts += (viewModel.state.snapshot.refsByCommit[relative.id] ?? []).filter { $0.kind == .branch || $0.kind == .remoteTrackingBranch }.map(\.shortName)
            let title = commit?.subject ?? relative.id.short
            return Command(id: "relative.\(relative.id)", title: .verbatim(title), icon: relation == .parent ? .arrowDownCircle : .arrowUpCircle, subtitle: parts.joined(separator: " · "), action: .run { [weak self] in self?.show(relative.id) })
        }
    }

    /// The whole history streams in; a commit not loaded yet is selected once the load finished.
    private func show(_ id: ObjectName) {
        guard viewModel.state.history.rowIndex(of: id) == nil, let load = viewModel.loader.loadTask else { return navigate(to: id) }
        Task { [weak self] in
            await load.value
            self?.navigate(to: id)
        }
    }
}
