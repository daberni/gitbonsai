import AppKit
import GitBonsaiCore
import GitEngine

extension StagingUseCase: CommandProvider {
    /// `files` are the focused file list's selection; nil while the list has no focus.
    /// `completion` hears how the discard ended.
    func fileCommands(for files: [FileSelection]?, completion: @escaping @MainActor (UseCaseOutcome) -> Void) -> [Command] {
        let keys = fileKeyState(for: files ?? [])
        let discard = files == nil ? .fileListNotFocused : CommandRules.discardFiles(keys)
        return [Command(.discardFile, blocker: discard, action: .run { [weak self] in self?.discard(files ?? [], completion: completion) })]
    }

    /// Space in the file list: stages the selected files when all have unstaged changes, unstages them when all are staged.
    func toggleFiles(_ files: [FileSelection]?, completion: @escaping @MainActor (UseCaseOutcome) -> Void) {
        guard let files else { return NSSound.beep() }
        let keys = fileKeyState(for: files)
        guard CommandRules.toggleFiles(keys) == nil else { return NSSound.beep() }
        let paths = files.map(\.path)
        if keys.allStageable { stage(paths, completion: completion) } else { unstage(paths, completion: completion) }
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        [
            Command(.stageAll, blocker: CommandRules.stageAll(state), action: .run { [weak self] in self?.stageAll() }),
            Command(.unstageAll, blocker: CommandRules.unstageAll(state), action: .run { [weak self] in self?.unstageAll() }),
            Command(.discardAll, blocker: CommandRules.discardAll(state), action: .run { [weak self] in self?.discardAll(.unstaged) }),
        ]
    }

    func workingDirectoryMenu() -> [[MenuEntry]] {
        var entry = MenuEntry(LocalizedStringResource("detail.workingDirectory.discardAll", defaultValue: "Discard all staged and unstaged changes…", bundle: .module)) { [weak self] in self?.discardAll(.everything) }
        entry.toolTip = "git restore --source=HEAD --staged --worktree -- :/"
        return [[entry]]
    }

    /// One "Discard…" for every working-directory selection: tracked changes are restored, untracked files go to the Trash.
    func indexItems(_ files: [FileTarget]) -> [MenuEntry] {
        let selections = files.map(\.selection)
        let paths = selections.map(\.path)
        guard selections.contains(where: { $0.isStageable || $0.isUnstageable }) else { return [] }
        let state = fileKeyState(for: selections)
        let stage = MenuEntry.action(LocalizedStringResource("files.menu.stage", defaultValue: "Stage", bundle: .module), disabledBecause: CommandRules.stageFiles(state)?.reason.text) { [weak self] in self?.stage(paths) }
        let unstage = MenuEntry.action(LocalizedStringResource("files.menu.unstage", defaultValue: "Unstage", bundle: .module), disabledBecause: CommandRules.unstageFiles(state)?.reason.text) { [weak self] in self?.unstage(paths) }
        let discard = MenuEntry.action(LocalizedStringResource("files.menu.discard", defaultValue: "Discard…", bundle: .module), disabledBecause: CommandRules.discardFiles(state)?.reason.text) { [weak self] in self?.discard(selections) }
        let entries = [stage, unstage, discard]
        return files.count == 1 ? entries.filter(\.isEnabled) : entries
    }
}
