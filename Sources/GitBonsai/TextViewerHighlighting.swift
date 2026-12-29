import GitBonsaiCore
import AppKit
import TextViewerModel

/// Syntax colours for the text of a viewer: tree-sitter parses it off the main thread, then the lines in view and a margin around them are coloured as they come into view.
/// The text shows plain at once; colours follow without blocking scrolling. After an edit only the text around it is parsed again, and only the lines that changed are coloured again.
@MainActor
final class TextViewerHighlighting {
    private weak var viewer: TextViewer?
    private var highlighter: SyntaxHighlighter?
    private var parse: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    /// Edits the highlighter does not know yet, oldest first.
    private var edits: [TextEdit] = []
    /// Lines whose colours are in the text storage.
    private var coloured = IndexSet()
    /// The text is still being parsed or lines in view lack their colours; tests wait for it before they look at the text.
    var isBusy: Bool {
        if parse != nil || pending != nil { return true }
        guard highlighter != nil, let visible = viewer?.visibleLineRange else { return false }
        return !edits.isEmpty || !coloured.contains(integersIn: visible)
    }

    init(viewer: TextViewer, document: TextDocument, language: SyntaxLanguage?) {
        self.viewer = viewer
        guard let language else { return }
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
        let range = NSRange(location: document.lineStarts[first], length: NSMaxRange(document.range(ofLine: last)) - document.lineStarts[first])
        run { [weak self] in
            let spans = await highlighter.spans(in: range)
            // After an edit in the meantime the range means other text.
            guard let self, !Task.isCancelled, edits.isEmpty else { return }
            apply(spans, in: range)
            coloured.insert(integersIn: first...last)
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

    private func apply(_ spans: [SyntaxSpan], in range: NSRange) {
        guard let storage = viewer?.textView.textStorage, NSMaxRange(range) <= storage.length else { return }
        storage.beginEditing()
        // Typed text keeps the colours it had, also where they no longer apply.
        if viewer?.isEditable == true { storage.addAttribute(.foregroundColor, value: Theme.ink, range: range) }
        for span in spans {
            let clipped = NSIntersectionRange(span.range, range)
            guard clipped.length > 0 else { continue }
            storage.addAttribute(.foregroundColor, value: Theme.Syntax.color(span.token), range: clipped)
        }
        storage.endEditing()
        viewer?.textView.needsDisplay = true
    }
}
