import GitBonsaiCore
import AppKit
import CodeEditTextView
import TextViewerModel

/// Finding in the text: the find bar, its matches and the current one.
extension TextViewer {
    func showFindBar(_ mode: TextViewerFindBar.Mode) {
        findBar.isHidden = false
        findBarHeight?.constant = Theme.TextViewer.findBarHeight
        findBar.show(mode)
    }

    func hideFindBar() {
        findBar.isHidden = true
        findBarHeight?.constant = 0
        find = nil
        currentMatch = nil
        backdrop.needsDisplay = true
        window?.makeFirstResponder(textView)
    }

    /// Runs a search and selects the first match after the caret.
    func search(_ query: String) {
        guard let document = content?.document else { return }
        find = TextFind(query, in: document)
        currentMatch = nil
        findNext(forward: true, from: textView.selectionManager.textSelections.first?.range.location ?? 0, inclusive: true)
        findBar.showCount(find?.matches.count ?? 0, current: currentMatch)
    }

    func findNext(forward: Bool) {
        let current = currentMatch.flatMap { find?.matches[$0].location } ?? textView.selectionManager.textSelections.first?.range.location ?? 0
        findNext(forward: forward, from: current, inclusive: false)
    }

    func findNext(forward: Bool, from offset: Int, inclusive: Bool) {
        guard let find, !find.matches.isEmpty else {
            if find != nil, !(find?.query.isEmpty ?? true) { NSSound.beep() }
            backdrop.needsDisplay = true
            return
        }
        let index = forward ? find.next(after: inclusive ? offset - 1 : offset, forward: true) : find.next(after: offset, forward: false)
        guard let index else { return }
        currentMatch = index
        let range = find.matches[index]
        textView.scrollToRange(range, center: true)
        findBar.showCount(find.matches.count, current: index)
        backdrop.needsDisplay = true
    }
}
