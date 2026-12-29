import GitBonsaiCore
import AppKit
import CodeEditTextView
import TextViewerModel

/// A match in one of the searched viewers.
struct FoundMatch {
    /// Not owned: the viewer that keeps the matches is among the searched ones.
    unowned let viewer: TextViewer
    /// Its index among the matches of that viewer.
    let match: Int
}

/// Finding in the text: the find bar, its matches and the current one.
extension TextViewer {
    func showFindBar(_ mode: TextViewerFindBar.Mode) {
        findBar.isHidden = false
        findBarHeight?.constant = Theme.TextViewer.findBarHeight
        findBar.show(mode)
    }

    func hideFindBar() {
        let last = currentFound.map { found[$0].viewer } ?? self
        findBar.isHidden = true
        findBarHeight?.constant = 0
        for viewer in viewersToSearch {
            viewer.find = nil
            viewer.currentMatch = nil
            viewer.backdrop.needsDisplay = true
        }
        found = []
        currentFound = nil
        window?.makeFirstResponder(last.textView)
    }

    private var viewersToSearch: [TextViewer] { [self] + searchedViewers().filter { $0 !== self } }

    /// A place among the texts of all searched viewers: by height first, since they lie over each other in the same coordinates.
    private struct Place: Comparable {
        let y: CGFloat
        let viewer: Int
        let offset: Int

        @MainActor init(_ offset: Int, in viewer: TextViewer, at index: Int) {
            y = viewer.content.map { viewer.linePositions.y(ofLine: $0.document.line(atOffset: offset)) } ?? 0
            self.viewer = index
            self.offset = offset
        }

        static func < (left: Place, right: Place) -> Bool { (left.y, left.viewer, left.offset) < (right.y, right.viewer, right.offset) }
    }

    /// Runs a search and goes to the first match after the caret.
    func search(_ query: String) {
        collectMatches(of: query)
        if found.isEmpty {
            if !query.isEmpty { NSSound.beep() }
            findBar.showCount(0, current: nil)
        } else {
            goToMatch(firstMatchAfterCaret)
        }
    }

    /// Finds the matches again after an edit. The view stays where the user types, so no match is the current one.
    func searchEditedText() {
        guard let query = find?.query else { return }
        collectMatches(of: query)
        findBar.showCount(found.count, current: nil)
    }

    private func collectMatches(of query: String) {
        let viewers = viewersToSearch
        var places: [(place: Place, viewer: TextViewer, match: Int)] = []
        for (index, viewer) in viewers.enumerated() {
            guard let document = viewer.content?.document else { continue }
            let find = TextFind(query, in: document, isSearched: viewer.isSearched)
            viewer.find = find
            viewer.currentMatch = nil
            viewer.backdrop.needsDisplay = true
            places += find.matches.enumerated().map { (Place($1.location, in: viewer, at: index), viewer, $0) }
        }
        if viewers.count > 1 { places.sort { $0.place < $1.place } }
        found = places.map { FoundMatch(viewer: $0.viewer, match: $0.match) }
        currentFound = nil
    }

    private var firstMatchAfterCaret: Int {
        let viewers = viewersToSearch
        let caret = caretPlace(in: viewers)
        return found.firstIndex { match in
            guard let range = match.viewer.find?.matches[match.match], let index = viewers.firstIndex(where: { $0 === match.viewer }) else { return false }
            return Place(range.location, in: match.viewer, at: index) >= caret
        } ?? 0
    }

    private func caretPlace(in viewers: [TextViewer]) -> Place {
        for (index, viewer) in viewers.enumerated() {
            if let caret = viewer.textView.selectionManager.textSelections.first?.range.location { return Place(caret, in: viewer, at: index) }
        }
        return Place(0, in: self, at: 0)
    }

    /// The next match in either direction; wraps around the ends of the text.
    func findNext(forward: Bool) {
        guard !found.isEmpty else {
            if find?.query.isEmpty == false { NSSound.beep() }
            return
        }
        guard let currentFound else {
            let following = firstMatchAfterCaret
            return goToMatch(forward ? following : (following + found.count - 1) % found.count)
        }
        goToMatch((currentFound + (forward ? 1 : found.count - 1)) % found.count)
    }

    private func goToMatch(_ index: Int) {
        for viewer in viewersToSearch where viewer.currentMatch != nil {
            viewer.currentMatch = nil
            viewer.backdrop.needsDisplay = true
        }
        let (viewer, match) = (found[index].viewer, found[index].match)
        currentFound = index
        viewer.currentMatch = match
        viewer.backdrop.needsDisplay = true
        if let range = viewer.find?.matches[match] { viewer.reveal(range) }
        findBar.showCount(found.count, current: index)
    }
}
