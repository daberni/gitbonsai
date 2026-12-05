import AppKit
import GitEngine

/// The staging commands for the command bar and the menu bar. The focused file list stages or unstages its selected files with Space and discards them with ⌘⌫; the diff's own keys run the hunk and line commands (`DiffViewController+Commands`).
extension RepositoryViewController {
    /// The selected working-directory files while the file list has the focus, nil otherwise.
    private var focusedFiles: [FileSelection]? {
        guard FileTable.isFocused(in: view.window), let list = detail.files.list else { return nil }
        return list.selection
    }

    var fileKeyState: FileKeyState {
        let files = focusedFiles ?? []
        let conflicted = Set(viewModel.status?.conflicted.map(\.path) ?? [])
        return FileKeyState(count: files.count, allStageable: !files.isEmpty && files.allSatisfy(\.isStageable), allUnstageable: !files.isEmpty && files.allSatisfy(\.isUnstageable), hasConflicts: files.contains { conflicted.contains($0.path) })
    }

    /// The file commands are always listed, disabled without a focused file list; the hunk or line commands only while the diff has the focus, by what the staging keys act on there.
    func stagingKeyCommands() -> [Command] {
        let files = focusedFiles
        let fileKeys = fileKeyState
        let fileBlocker: (CommandBlocker?) -> CommandBlocker? = { files == nil ? .fileListNotFocused : $0 }
        var commands = [
            Command(.toggleFile, blocker: fileBlocker(CommandRules.toggleFiles(fileKeys))) { [weak self] in self?.toggleFocusedFiles() },
            Command(.discardFile, blocker: fileBlocker(CommandRules.discardFiles(fileKeys))) { [weak self] in self?.staging.discard(files ?? []) },
        ]
        let keys = diff.keyState
        guard keys.hasFocus else { return commands }
        let lines = diff.selectsLines
        commands += [
            Command(lines ? .stageLines : .stageHunk, blocker: CommandRules.stageHunk(keys)) { [weak self] in self?.diff.runCurrentHunkAction() },
            Command(lines ? .unstageLines : .unstageHunk, blocker: CommandRules.unstageHunk(keys)) { [weak self] in self?.diff.runCurrentHunkAction() },
            Command(lines ? .toggleLines : .toggleHunk, blocker: CommandRules.toggleHunk(keys)) { [weak self] in self?.diff.runCurrentHunkAction() },
            Command(lines ? .discardLines : .discardHunk, blocker: CommandRules.discardHunk(keys)) { [weak self] in self?.diff.discardCurrentHunk() },
        ]
        return commands
    }

    /// Space in the file list: stages the selected files when all have unstaged changes, unstages them when all are staged.
    func toggleFocusedFiles() {
        let keys = fileKeyState
        guard let files = focusedFiles, CommandRules.toggleFiles(keys) == nil else { return NSSound.beep() }
        let paths = files.map(\.path)
        if keys.allStageable { staging.stage(paths) } else { staging.unstage(paths) }
    }
}
