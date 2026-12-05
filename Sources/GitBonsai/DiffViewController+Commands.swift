import AppKit
import GitEngine

/// The diff in the history pane takes single keys as in magit while it has the focus: `j`/`k` step through hunks, `n`/`p` through files, `s`, `u`, Space and `d` stage, unstage, toggle and discard the selected lines or the current hunk.
/// The keys reach the diff's root view up the responder chain, so no menu item claims them and typing elsewhere is never taken; the command bar and the menu bar offer the same actions without them.
extension DiffViewController: CommandProvider {

    var keyState: DiffKeyState {
        let showsWholeFile = !fileViewer.isHidden
        return DiffKeyState(hasFocus: DiffRootView.focused(in: view.window) === view, stops: showsWholeFile ? hunkStarts.count : scroll.isHidden ? 0 : hunks.hunkCount, showsWholeFile: showsWholeFile, hunksChanged: style.options.changesHunks, isStageable: selection?.isStageable == true, isUnstageable: selection?.isUnstageable == true)
    }

    func commands(_ state: RepositoryCommandState) -> [Command] {
        let keys = keyState
        return [
            Command(.nextHunk, blocker: CommandRules.stepHunk(keys)) { [weak self] in self?.stepHunk(forward: true) },
            Command(.previousHunk, blocker: CommandRules.stepHunk(keys)) { [weak self] in self?.stepHunk(forward: false) },
            Command(.nextFile, blocker: CommandRules.stepFile(keys)) { [weak self] in self?.onStepFile?(1) },
            Command(.previousFile, blocker: CommandRules.stepFile(keys)) { [weak self] in self?.onStepFile?(-1) },
        ]
    }

    /// One key typed inside the diff; a key the diff does not use goes on, a used one that cannot act now beeps.
    func handleKey(_ key: String) -> Bool {
        let keys = keyState
        let blocker: CommandBlocker?
        let run: () -> Void
        switch key {
        case "j": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: true) })
        case "k": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: false) })
        case "n": (blocker, run) = (CommandRules.stepFile(keys), { self.onStepFile?(1) })
        case "p": (blocker, run) = (CommandRules.stepFile(keys), { self.onStepFile?(-1) })
        case "s": (blocker, run) = (CommandRules.stageHunk(keys), runCurrentHunkAction)
        case "u": (blocker, run) = (CommandRules.unstageHunk(keys), runCurrentHunkAction)
        case " ": (blocker, run) = (CommandRules.toggleHunk(keys), runCurrentHunkAction)
        case "d": (blocker, run) = (CommandRules.discardHunk(keys), discardCurrentHunk)
        default: return false
        }
        if blocker == nil { run() } else { NSSound.beep() }
        return true
    }

    /// `j` and `k`: the next or previous hunk becomes current and moves to the top; in the "Whole file" mode the next or previous change.
    func stepHunk(forward: Bool) {
        if !fileViewer.isHidden { return jumpToChange(forward: forward) }
        let top = hunks.hunk(at: scroll.contentView.bounds.minY)
        guard let target = HunkNavigation.target(current: hunks.currentHunk, top: top, count: hunks.hunkCount, forward: forward) else { NSSound.beep(); return }
        hunks.currentHunk = target
        scrollToTop(hunk: target)
    }

    /// Changed lines are selected in a hunk: the staging keys take those lines instead of the hunk.
    var selectsLines: Bool {
        guard let hunk = hunks.selectedHunk else { return false }
        return !changedLines(hunks.selectedLines(ofHunk: hunk), inHunk: hunk).isEmpty
    }

    /// The hunk with selected lines, else the current one, else the one at the top of the view.
    private var actionHunk: Int? {
        guard hunks.hunkCount > 0 else { return nil }
        return hunks.selectedHunk ?? hunks.currentHunk ?? hunks.hunk(at: scroll.contentView.bounds.minY)
    }

    /// Staging or unstaging follows the side the diff shows, as the hunk's own button does; the rules keep `s` to unstaged and `u` to staged changes.
    func runCurrentHunkAction() {
        guard let hunk = actionHunk else { return }
        hunks.currentHunk = hunk
        runHunkAction(hunk)
    }

    func discardCurrentHunk() {
        guard let hunk = actionHunk else { return }
        hunks.currentHunk = hunk
        discardHunk(hunk)
    }
}
