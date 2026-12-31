import Foundation
import GitBonsaiCore
import GitEngine

extension ConflictToolsUseCase {
    /// Opening and comparing work on one file; for several they stay visible, disabled, with the reason.
    func menuItems(for paths: [String], sides: ConflictSides, status: ConflictStatus, prompter: any Prompting, openConflict: @escaping (String) -> Void, openMergeTool: @escaping (String) -> Void) -> [MenuEntry] {
        let single = paths.count == 1 ? paths[0] : nil
        let isBinary = single.map(status.binary.contains) ?? false
        let reason = Self.inspectionBlocker(for: single, isBinary: isBinary)?.text

        var open = MenuEntry(LocalizedStringResource("conflict.menu.openConflictView", defaultValue: "Open in Conflict View", bundle: .module)) { if let single { openConflict(single) } }
        open.disabledReason = single == nil ? reason : nil
        let toolTitle = status.mergeTool.map { LocalizedStringResource("conflict.menu.openMergeTool", defaultValue: "Open in \($0)", bundle: .module, comment: "Opens the conflicted file in git's merge tool; the argument is git's name of the tool") } ?? LocalizedStringResource("conflict.menu.openMergeToolDefault", defaultValue: "Open in Merge Tool", bundle: .module)
        var tool = MenuEntry(toolTitle) { if let single { openMergeTool(single) } }
        // The tool starts from the conflict's three versions and would write over a resolution.
        let isResolved = single.map(status.resolvedConflicts.contains) ?? false
        let resolvedReason = LocalizedStringResource("conflict.menu.resolvedReason", defaultValue: "Already resolved; restore the conflict markers first", bundle: .module, comment: "Why the merge tool is disabled: the file on disk has no conflict left, and the tool would write over it")
        tool.disabledReason = (isResolved ? resolvedReason : mergeToolBlocker(for: single, isBinary: isBinary))?.text
        tool.toolTip = "git mergetool --gui"
        let compares: [(LocalizedStringResource, ConflictStage)] = [
            (LocalizedStringResource("conflict.menu.compareBase", defaultValue: "with the common Base", bundle: .module, comment: "Entry of the Compare submenu: the working file against the merge base."), .base),
            (LocalizedStringResource("conflict.menu.compareSide", defaultValue: "with \(sides.ours)", bundle: .module, comment: "Entry of the Compare submenu; the argument is the branch or commit of one side."), .ours),
            (LocalizedStringResource("conflict.menu.compareSide", defaultValue: "with \(sides.theirs)", bundle: .module, comment: "Entry of the Compare submenu; the argument is the branch or commit of one side."), .theirs),
        ]
        var compare = MenuEntry(LocalizedStringResource("conflict.menu.compare", defaultValue: "Compare in Diff Tool", bundle: .module), submenu: [compares.map { title, stage in
            var item = MenuEntry(title) { [weak self] in if let single { self?.compareConflict(single, against: stage, prompter: prompter) } }
            item.toolTip = "git difftool --\(stage.rawValue)"
            return item
        }])
        compare.disabledReason = reason
        return [open, tool, compare, logEntry(for: paths, prompter: prompter)]
    }

    func logEntry(for paths: [String], prompter: any Prompting) -> MenuEntry {
        var log = MenuEntry(LocalizedStringResource("conflict.menu.log", defaultValue: "Show Commits behind the Conflict", bundle: .module)) { [weak self] in self?.showConflictCommits(paths, prompter: prompter) }
        log.toolTip = "git log --merge"
        return log
    }

    func mergeToolBlocker(for path: String?, isBinary: Bool) -> LocalizedStringResource? {
        if let reason = Self.inspectionBlocker(for: path, isBinary: isBinary) { return reason }
        if let path, isMerging(path) { return LocalizedStringResource("conflict.menu.mergeToolRunning", defaultValue: "The merge tool is already open for this file", bundle: .module) }
        return nil
    }

    static let binaryReason = LocalizedStringResource("conflict.menu.binaryReason", defaultValue: "Binary files can only take one side or be deleted", bundle: .module)

    private static func inspectionBlocker(for path: String?, isBinary: Bool) -> LocalizedStringResource? {
        guard path != nil else { return LocalizedStringResource("conflict.menu.oneAtATime", defaultValue: "Opens one file at a time", bundle: .module) }
        if isBinary { return binaryReason }
        return nil
    }

    private func compareConflict(_ path: String, against stage: ConflictStage, prompter: any Prompting) {
        Task {
            do {
                try await compare(path, against: stage)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.file.diffToolNotStarted", defaultValue: "Couldn’t Start Diff Tool", bundle: .module))
            }
        }
    }

    private func showConflictCommits(_ paths: [String], prompter: any Prompting) {
        Task {
            do {
                let commits = try await self.commits(touching: paths)
                let details = commits.map { "\($0.id.short)  \($0.subject)  (\($0.author))" }.joined(separator: "\n")
                prompter.showSheet(title: LocalizedStringResource("conflict.log.title", defaultValue: "Commits behind the Conflict", bundle: .module), summary: LocalizedStringResource("conflict.log.summary", defaultValue: "\(commits.count) commits of both sides touch the conflicted files (git log --merge).", bundle: .module), details: details.isEmpty ? nil : details)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.conflict.logFailed", defaultValue: "Commits not listed", bundle: .module))
            }
        }
    }
}
