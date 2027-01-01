import GitBonsaiCore
import AppKit
import TextViewerModel

/// Syntax colours for the text of a viewer: tree-sitter parses it off the main thread, then the lines in view and a margin around them are coloured as they come into view.
/// The text shows plain at once; colours follow without blocking scrolling. They stay beside the text and are asked for as it draws: in the text they would have Core Text lay out the lines anew, which takes long in a minified file. After an edit only the text around it is parsed again, and only the lines that changed are coloured again.
@MainActor
final class TextViewerHighlighting {
    private weak var viewer: TextViewer?
    private var highlighter: SyntaxHighlighter?
    private var parse: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    /// Edits the highlighter does not know yet, oldest first.
    private var edits: [TextEdit] = []
    /// What each character of the text is, nil for plain text and for lines not yet `coloured`.
    private var tokens: [SyntaxToken?] = []
    private var coloured = IndexSet()
    /// The text is still being parsed or lines in view lack their colours; tests wait for it before they look at the text.
    var isBusy: Bool {
        if parse != nil || pending != nil { return true }
        guard highlighter != nil, let visible = viewer?.visibleLineRange else { return false }
        return !edits.isEmpty || !coloured.contains(integersIn: visible)
    }

    init(viewer: TextViewer, document: TextDocument, language: SyntaxLanguage) {
        self.viewer = viewer
        tokens = Array(repeating: nil, count: document.length)
        parse = Task { [weak self] in
            let interval = Signposts.begin("textViewer.highlight", language.rawValue)
            let highlighter = await Task.detached(priority: .userInitiated) { await SyntaxHighlighter.make(for: document, language: language) }.value
            interval.end(highlighter == nil ? "plain" : "parsed")
            guard let self, !Task.isCancelled else { return }
            self.highlighter = highlighter
            parse = nil
            highlightVisibleLines()
        }
    }

    func cancel() {
        parse?.cancel()
        pending?.cancel()
    }

    /// Takes note of an edit; the next `highlightVisibleLines()` passes it on.
    func textChanged(by edit: TextEdit) {
        guard parse != nil || highlighter != nil else { return }
        edits.append(edit)
        coloured = edit.moved(coloured)
        // Typed text takes the colour before it until it is parsed.
        let typed = edit.range.location > 0 ? tokens[edit.range.location - 1] : nil
        tokens.replaceSubrange(edit.range.location..<edit.range.upperBound, with: repeatElement(typed, count: edit.newLength))
    }

    /// Colours the lines in view plus a margin, skipping lines already coloured; one request runs at a time and the latest text and scroll position win.
    func highlightVisibleLines() {
        guard let highlighter, let viewer, let document = viewer.content?.document, pending == nil else { return }
        guard edits.isEmpty else { return parseEdits(of: document, with: highlighter) }
        guard let visible = viewer.visibleLineRange else { return }
        let margin = Theme.TextViewer.highlightMargin
        let wanted = max(0, visible.lowerBound - margin)...min(document.lineCount - 1, visible.upperBound + margin)
        let missing = IndexSet(integersIn: wanted).subtracting(coloured)
        guard let first = missing.first, let last = missing.last else { return }
        let range = document.range(ofLines: first...last)
        run { [weak self] in
            let found = await highlighter.tokens(in: range)
            // After an edit in the meantime the range means other text.
            guard let self, !Task.isCancelled, edits.isEmpty else { return }
            tokens.replaceSubrange(range.location..<range.upperBound, with: found)
            coloured.insert(integersIn: first...last)
            viewer.redrawText()
        }
    }

    private func parseEdits(of document: TextDocument, with highlighter: SyntaxHighlighter) {
        let known = edits
        edits = []
        run { [weak self] in
            let ranges = await highlighter.update(to: document.text, after: known)
            guard let self, !Task.isCancelled else { return }
            var changed = IndexSet()
            for range in ranges { changed.insert(integersIn: document.line(atOffset: range.location)...document.line(atOffset: NSMaxRange(range))) }
            // Edits made in the meantime moved the lines on.
            for edit in edits { changed = edit.moved(changed) }
            coloured.subtract(changed)
        }
    }

    private func run(_ step: @escaping () async -> Void) {
        pending = Task { [weak self] in
            await step()
            guard let self, !Task.isCancelled else { return }
            pending = nil
            highlightVisibleLines()
        }
    }

    func colours(in range: NSRange) -> [(range: NSRange, color: NSColor)] {
        let characters = (range.location..<range.upperBound).clamped(to: tokens.indices)
        var colours: [(range: NSRange, color: NSColor)] = []
        var start = characters.lowerBound
        while start < characters.upperBound {
            let token = tokens[start]
            let end = tokens[start..<characters.upperBound].firstIndex { $0 != token } ?? characters.upperBound
            if let token { colours.append((NSRange(location: start, length: end - start), Theme.Syntax.color(token))) }
            start = end
        }
        return colours
    }
}
