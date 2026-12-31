import GitBonsaiCore
import AppKit
import GitEngine

/// Stepping through the hunks, and staging, unstaging or discarding a hunk or the selected lines. Hunks are counted through all files shown.
extension DiffViewController {
    // MARK: Hunk headers and menus

    private static func buttonTitle(onLines: Bool, lines: String, hunk: String) -> DiffHunkView.ButtonTitle {
        DiffHunkView.ButtonTitle(shown: onLines ? lines : hunk, reserving: [lines, hunk])
    }

    func configure(_ header: DiffHunkView, hunk: Int) {
        guard let (file, diff, index) = content(ofHunk: hunk) else { return }
        let onLines = text.selectedLines[hunk] != nil
        let action: DiffHunkView.ButtonTitle? = if file.selection.isUnstageable {
            Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.unstage", defaultValue: "Unstage Lines", bundle: .module), hunk: String(localized: "diff.hunk.unstage", defaultValue: "Unstage Hunk", bundle: .module))
        } else if file.selection.isStageable {
            Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.stage", defaultValue: "Stage Lines", bundle: .module), hunk: String(localized: "diff.hunk.stage", defaultValue: "Stage Hunk", bundle: .module))
        } else {
            nil
        }
        let discard: DiffHunkView.ButtonTitle? = file.selection.isStageable ? Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.discard", defaultValue: "Discard Lines", bundle: .module), hunk: String(localized: "diff.hunk.discard", defaultValue: "Discard Hunk", bundle: .module)) : nil
        header.show(diff.hunks[index], action: action, discard: discard, blockedReason: onLines ? blockedReason(for: text.selectedLines) : nil)
        header.onAction = { [weak self] in self?.runHunkAction(hunk) }
        header.onDiscard = { [weak self] in self?.discardHunk(hunk) }
    }

    /// "Stage Lines", "Unstage Lines" and "Discard Lines…" for lines of the working directory; disabled ones say why in their tooltip.
    func contextMenuItems(for lines: [Int: IndexSet]) -> [NSMenuItem] {
        guard let hunk = lines.keys.first, let selection = content(ofHunk: hunk)?.file.selection, selection.isStageable || selection.isUnstageable else { return [] }
        let reason = blockedReason(for: lines)
        var items: [NSMenuItem] = []
        if selection.isUnstageable {
            items.append(LineMenuItem(title: String(localized: "diff.lines.unstage", defaultValue: "Unstage Lines", bundle: .module)) { [weak self] in self?.runLineAction(lines, discarding: false) })
        } else {
            items.append(LineMenuItem(title: String(localized: "diff.lines.stage", defaultValue: "Stage Lines", bundle: .module)) { [weak self] in self?.runLineAction(lines, discarding: false) })
            items.append(LineMenuItem(title: String(localized: "diff.lines.menu.discard", defaultValue: "Discard Lines…", bundle: .module)) { [weak self] in self?.runLineAction(lines, discarding: true) })
        }
        for item in items {
            item.isEnabled = reason == nil
            item.toolTip = reason
        }
        return items
    }

    private func blockedReason(for lines: [Int: IndexSet]) -> String? {
        changedLines(lines).isEmpty ? CommandRules.Blocker.onlyContextSelected.reason.text : nil
    }

    // MARK: Staging

    private func content(ofHunk hunk: Int) -> (file: DiffFile, diff: FileDiff, index: Int)? {
        let shown = text.text
        guard shown.hunks.indices.contains(hunk), let diff = shown.files[shown.hunks[hunk].file].diff else { return nil }
        return (shown.files[shown.hunks[hunk].file], diff, shown.hunks[hunk].index)
    }

    /// The added and removed lines among `lines`, by the hunks of their file's diff; all lines selected together are of one file.
    private func changedLines(_ lines: [Int: IndexSet]) -> [Int: IndexSet] {
        var changed: [Int: IndexSet] = [:]
        for (hunk, lines) in lines {
            guard let (file, _, index) = content(ofHunk: hunk) else { continue }
            let inHunk = file.changedLines(lines, inHunk: index)
            if !inHunk.isEmpty { changed[index] = inHunk }
        }
        return changed
    }

    /// Stages or unstages the hunk, or the selected lines when it has some.
    func runHunkAction(_ hunk: Int) {
        guard let (file, diff, index) = content(ofHunk: hunk) else { return }
        if text.selectedLines[hunk] != nil { return runLineAction(text.selectedLines, discarding: false) }
        if file.selection.isUnstageable { staging.unstage(diff.hunks[index], of: diff) } else { staging.stage(diff.hunks[index], of: diff) }
    }

    /// Discards the hunk, or the selected lines when it has some.
    private func discardHunk(_ hunk: Int) {
        guard let (file, diff, index) = content(ofHunk: hunk), file.selection.isStageable else { return }
        if text.selectedLines[hunk] != nil { return runLineAction(text.selectedLines, discarding: true) }
        staging.discard(diff.hunks[index], of: diff, untracked: file.selection.source == .untracked)
    }

    /// Stages, unstages or discards the changed lines among `lines`.
    func runLineAction(_ lines: [Int: IndexSet], discarding: Bool) {
        let changed = changedLines(lines)
        guard !changed.isEmpty, let hunk = lines.keys.first, let (file, diff, _) = content(ofHunk: hunk) else { return }
        let selection = file.selection
        if discarding {
            guard selection.isStageable else { return }
            staging.discard(lines: changed, of: diff, in: selection.source)
        } else if selection.isUnstageable {
            staging.unstage(lines: changed, of: diff)
        } else if selection.isStageable {
            staging.stage(lines: changed, of: diff, in: selection.source)
        }
    }

    // MARK: Stepping

    /// Near the end several hunks can share one scroll position; a jump goes to the next hunk that actually moves the view, and beeps when none does.
    func jumpToHunk(forward: Bool) {
        let current = text.viewer.topOffset
        let hunks = text.text.hunks.indices
        let target = forward ? hunks.first { text.offset(ofHunk: $0) > current } : hunks.last { text.offset(ofHunk: $0) < current }
        guard let target else { return NSSound.beep() }
        text.scrollToTop(hunk: target)
    }

    /// `j` and `k`: the next or previous hunk becomes current and moves to the top. A whole file has no headers to mark, so there they go from change to change.
    private func stepHunk(forward: Bool) {
        guard let top = text.topHunk else { return NSSound.beep() }
        let hunks = text.text.hunks
        guard hunks[text.currentHunk ?? top].hasHeader else {
            text.currentHunk = nil
            return jumpToHunk(forward: forward)
        }
        guard let target = HunkNavigation.target(current: text.currentHunk, top: top, count: hunks.count, forward: forward) else { return NSSound.beep() }
        text.currentHunk = target
        text.scrollToTop(hunk: target)
    }

    /// Through the files shown, then on through the file list.
    private func stepFile(forward: Bool) {
        guard text.stepFile(forward: forward) else { return onStepFile?(forward ? 1 : -1) ?? () }
        // The keys act on what the file now in view shows.
        text.currentHunk = nil
    }

    // MARK: Commands

    /// The hunk with selected lines, else the current one, else the one at the top of the view.
    private var actionHunk: Int? { text.selectedLines.keys.min() ?? text.currentHunk ?? text.topHunk }

    private var keyState: DiffKeyState {
        let file = actionHunk.flatMap { content(ofHunk: $0)?.file } ?? text.topFile.map { text.text.files[$0] }
        let showsWholeFile = if case .wholeFile = file?.content { true } else { false }
        let onlyContext = !text.selectedLines.isEmpty && changedLines(text.selectedLines).isEmpty
        return DiffKeyState(hasFocus: editor == nil && DiffRootView.focused(in: view.window) === view, stops: text.text.hunks.count, showsWholeFile: showsWholeFile, selectsOnlyContext: onlyContext, isStageable: file?.selection.isStageable == true, isUnstageable: file?.selection.isUnstageable == true, isEditable: offersEditing)
    }

    func stagingCommands() -> [Command] {
        let keys = keyState
        guard keys.hasFocus else { return [] }
        let lines = !text.selectedLines.isEmpty
        return [
            Command(lines ? .stageLines : .stageHunk, blocker: CommandRules.stageHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .unstageLines : .unstageHunk, blocker: CommandRules.unstageHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .toggleLines : .toggleHunk, blocker: CommandRules.toggleHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .discardLines : .discardHunk, blocker: CommandRules.discardHunk(keys), action: .run { [weak self] in self?.discardCurrentHunk() }),
        ]
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        let keys = keyState
        return [
            Command(.nextHunk, blocker: CommandRules.stepHunk(keys), action: .run { [weak self] in self?.stepHunk(forward: true) }),
            Command(.previousHunk, blocker: CommandRules.stepHunk(keys), action: .run { [weak self] in self?.stepHunk(forward: false) }),
            Command(.nextFile, blocker: CommandRules.stepFile(keys), action: .run { [weak self] in self?.stepFile(forward: true) }),
            Command(.previousFile, blocker: CommandRules.stepFile(keys), action: .run { [weak self] in self?.stepFile(forward: false) }),
            Command(.editFile, blocker: CommandRules.editFile(keys), action: .run { [weak self] in self?.edit() }),
            Command(.saveFile, blocker: editor?.hasUnsavedEdits == true ? nil : .noChanges, action: .run { [weak self] in self?.editor?.save() }),
        ]
    }

    /// One key typed inside the diff; a key the diff does not use goes on, a used one that cannot act now beeps.
    func handleKey(_ key: String) -> Bool {
        guard editor == nil else { return false }
        let keys = keyState
        let blocker: CommandRules.Blocker?
        let run: () -> Void
        switch key {
        case "j": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: true) })
        case "k": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: false) })
        case "n": (blocker, run) = (CommandRules.stepFile(keys), { self.stepFile(forward: true) })
        case "p": (blocker, run) = (CommandRules.stepFile(keys), { self.stepFile(forward: false) })
        case "s": (blocker, run) = (CommandRules.stageHunk(keys), runCurrentHunkAction)
        case "u": (blocker, run) = (CommandRules.unstageHunk(keys), runCurrentHunkAction)
        case " ": (blocker, run) = (CommandRules.toggleHunk(keys), runCurrentHunkAction)
        case "d": (blocker, run) = (CommandRules.discardHunk(keys), discardCurrentHunk)
        case "e": (blocker, run) = (CommandRules.editFile(keys), edit)
        default: return false
        }
        if blocker == nil { run() } else { NSSound.beep() }
        return true
    }

    /// Staging or unstaging follows the side the diff shows, as the hunk's own button does; the rules keep `s` to unstaged and `u` to staged changes.
    private func runCurrentHunkAction() {
        guard let hunk = actionHunk else { return }
        text.currentHunk = hunk
        runHunkAction(hunk)
    }

    private func discardCurrentHunk() {
        guard let hunk = actionHunk else { return }
        text.currentHunk = hunk
        discardHunk(hunk)
    }
}

/// A menu item that runs a closure.
final class LineMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run(_ sender: Any?) { handler() }
}
