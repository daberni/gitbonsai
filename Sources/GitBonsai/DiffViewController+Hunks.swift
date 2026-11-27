import AppKit
import GitEngine
import TextViewerModel

/// The hunks of the "Diff" mode: their lines for the viewer, their headers' actions, and staging, unstaging or discarding the selected lines.
extension DiffViewController: DiffHunkStackDelegate {
    func content(ofHunk hunk: Int) -> TextViewer.Content {
        guard let shown, shown.hunks.indices.contains(hunk) else { return TextViewer.Content(document: TextDocument(lines: [])) }
        // Colours come from both whole versions of the file; a hunk alone would cut strings and comments apart.
        return diffContent(of: shown.hunks[hunk].lines, language: nil) { self.style.change(ofHunk: hunk, line: $0) }
    }

    func colours(ofHunk hunk: Int) -> [(line: Int, columns: Range<Int>, color: NSColor)] {
        guard let syntax = style.syntax, let shown, shown.hunks.indices.contains(hunk) else { return [] }
        return shown.hunks[hunk].lines.enumerated().flatMap { index, line in
            syntax.styles(of: line).compactMap { styled -> (line: Int, columns: Range<Int>, color: NSColor)? in
                guard let token = DiffSyntax.token(ofStyle: styled.style) else { return nil }
                return (index, Self.utf16Columns(of: styled.range, in: line.text), Theme.Syntax.color(token))
            }
        }
    }

    private static func buttonTitle(onLines: Bool, lines: String, hunk: String) -> DiffHunkView.ButtonTitle {
        DiffHunkView.ButtonTitle(shown: onLines ? lines : hunk, reserving: [lines, hunk])
    }

    func configure(_ header: DiffHunkView, hunk: Int, selectedLines: IndexSet) {
        guard let shown, shown.hunks.indices.contains(hunk) else { return }
        let onLines = !changedLines(selectedLines, inHunk: hunk).isEmpty
        let action: DiffHunkView.ButtonTitle? = if selection?.isUnstageable == true {
            Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.unstage", defaultValue: "Unstage Lines", bundle: .module), hunk: String(localized: "diff.hunk.unstage", defaultValue: "Unstage Hunk", bundle: .module))
        } else if selection?.isStageable == true {
            Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.stage", defaultValue: "Stage Lines", bundle: .module), hunk: String(localized: "diff.hunk.stage", defaultValue: "Stage Hunk", bundle: .module))
        } else {
            nil
        }
        let discard: DiffHunkView.ButtonTitle? = selection?.isStageable == true ? Self.buttonTitle(onLines: onLines, lines: String(localized: "diff.lines.discard", defaultValue: "Discard Lines", bundle: .module), hunk: String(localized: "diff.hunk.discard", defaultValue: "Discard Hunk", bundle: .module)) : nil
        header.show(shown.hunks[hunk], action: action, discard: discard, blockedReason: hunkBlockedReason)
        header.onAction = { [weak self] in self?.runHunkAction(hunk) }
        header.onDiscard = { [weak self] in self?.discardHunk(hunk) }
    }

    /// "Stage Lines", "Unstage Lines" and "Discard Lines…" for a selection in the working directory; disabled ones say why in their tooltip.
    func contextMenuItems(hunk: Int, selectedLines: IndexSet) -> [NSMenuItem] {
        guard let selection, selection.isStageable || selection.isUnstageable, !selectedLines.isEmpty else { return [] }
        let lines = changedLines(selectedLines, inHunk: hunk)
        let reason = hunkBlockedReason ?? (lines.isEmpty ? String(localized: "diff.lines.onlyContext", defaultValue: "Select added or removed lines to stage, unstage or discard them.", bundle: .module, comment: "Tooltip of the disabled line actions while only unchanged lines are selected") : nil)
        var items: [NSMenuItem] = []
        if selection.isUnstageable {
            items.append(LineMenuItem(title: String(localized: "diff.lines.unstage", defaultValue: "Unstage Lines", bundle: .module)) { [weak self] in self?.runLineAction(lines, inHunk: hunk, discarding: false) })
        } else {
            items.append(LineMenuItem(title: String(localized: "diff.lines.stage", defaultValue: "Stage Lines", bundle: .module)) { [weak self] in self?.runLineAction(lines, inHunk: hunk, discarding: false) })
            items.append(LineMenuItem(title: String(localized: "diff.lines.menu.discard", defaultValue: "Discard Lines…", bundle: .module)) { [weak self] in self?.runLineAction(lines, inHunk: hunk, discarding: true) })
        }
        for item in items {
            item.isEnabled = reason == nil
            item.toolTip = reason
        }
        return items
    }

    /// The added and removed lines among `lines` of a hunk; context lines take no part in a line action.
    func changedLines(_ lines: IndexSet, inHunk hunk: Int) -> IndexSet {
        guard let shown, shown.hunks.indices.contains(hunk) else { return [] }
        let hunkLines = shown.hunks[hunk].lines
        return lines.filteredIndexSet { hunkLines.indices.contains($0) && hunkLines[$0].kind != .context }
    }

    /// Stages, unstages or discards the selected lines. Discarding every line of an untracked file deletes it, which asks as for the whole file.
    func runLineAction(_ lines: IndexSet, inHunk hunk: Int, discarding: Bool) {
        guard !style.options.changesHunks, let selection, let diff, diff.hunks.indices.contains(hunk), !lines.isEmpty else { return }
        if discarding {
            guard selection.isStageable else { return }
            let changed = changedLines(IndexSet(diff.hunks[hunk].lines.indices), inHunk: hunk)
            if selection.source == .untracked, diff.hunks.count == 1, lines == changed { return staging.discard(diff.hunks[hunk], of: diff, untracked: true) }
            staging.discard(lines: [hunk: lines], of: diff, in: selection.source)
        } else if selection.isUnstageable {
            staging.apply(lines: [hunk: lines], of: diff, in: selection.source, .unstage)
        } else if selection.isStageable {
            staging.apply(lines: [hunk: lines], of: diff, in: selection.source, .stage)
        }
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
