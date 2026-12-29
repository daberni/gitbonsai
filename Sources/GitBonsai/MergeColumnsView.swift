import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// Ours, the result and theirs side by side as three text viewers, each its own file without padding, with a connector strip between a side and the result.
/// The strips draw a band from each change's lines in the side to its lines in the result and hold the buttons that take, add or untake it. The columns scroll together, region by region; the result can be typed into.
final class MergeColumnsView: NSView {
    typealias M = Theme.Conflict
    /// A connector button was clicked: the change, the side and what the button does.
    var onAction: ((Int, ConflictSide, MergeColumnsModel.Action) -> Void)?
    /// The user typed into the result: the lines that went, and those in their place.
    var onEdit: ((_ removed: Range<Int>, _ inserted: [String]) -> Void)?

    private let oursViewer = TextViewer()
    private let resultViewer = TextViewer()
    private let theirsViewer = TextViewer()
    private let oursConnector = MergeConnectorView(side: .ours)
    private let theirsConnector = MergeConnectorView(side: .theirs)
    private let oursCaption = NSTextField(labelWithString: "")
    private let resultCaption = NSTextField(labelWithString: "")
    private let theirsCaption = NSTextField(labelWithString: "")
    private var isSyncing = false
    private var model: MergeColumnsModel?
    private var language: SyntaxLanguage?

    init() {
        super.init(frame: .zero)
        resultViewer.isEditable = true
        resultViewer.backdropWash = Theme.ink.withAlphaComponent(M.resultTint)
        resultViewer.caretLineWash = Theme.ink.withAlphaComponent(M.caretLineTint)
        oursViewer.alphaValue = M.sideDim
        theirsViewer.alphaValue = M.sideDim
        resultViewer.onTextChange = { [weak self] in self?.typed($0) }
        oursViewer.textView.setAccessibilityIdentifier("conflict.column.ours")
        resultViewer.textView.setAccessibilityIdentifier("conflict.column.result")
        theirsViewer.textView.setAccessibilityIdentifier("conflict.column.theirs")
        for connector in [oursConnector, theirsConnector] {
            connector.onAction = { [weak self, side = connector.side] change, action in self?.onAction?(change, side, action) }
            connector.hatchPhase = { [weak self, weak connector] in
                guard let self, let connector else { return 0 }
                return self.hatchPhase(in: connector)
            }
        }
        oursConnector.sideY = { [weak self] line in self?.y(ofLine: line, in: self?.oursViewer, for: self?.oursConnector) ?? 0 }
        oursConnector.resultY = { [weak self] line in self?.y(ofLine: line, in: self?.resultViewer, for: self?.oursConnector) ?? 0 }
        theirsConnector.sideY = { [weak self] line in self?.y(ofLine: line, in: self?.theirsViewer, for: self?.theirsConnector) ?? 0 }
        theirsConnector.resultY = { [weak self] line in self?.y(ofLine: line, in: self?.resultViewer, for: self?.theirsConnector) ?? 0 }
        for caption in [oursCaption, resultCaption, theirsCaption] {
            caption.font = Theme.label
            caption.textColor = Theme.inkMuted
            caption.lineBreakMode = .byTruncatingTail
            caption.allowsExpansionToolTips = true
        }
        for viewer in viewers {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: viewer.scroll.contentView)
        }

        addConstrainedSubviews([oursCaption, resultCaption, theirsCaption, oursViewer, oursConnector, resultViewer, theirsConnector, theirsViewer])
        let inset = M.captionInset
        NSLayoutConstraint.activate([
            oursViewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            oursConnector.leadingAnchor.constraint(equalTo: oursViewer.trailingAnchor),
            oursConnector.widthAnchor.constraint(equalToConstant: M.connectorWidth),
            resultViewer.leadingAnchor.constraint(equalTo: oursConnector.trailingAnchor),
            theirsConnector.leadingAnchor.constraint(equalTo: resultViewer.trailingAnchor),
            theirsConnector.widthAnchor.constraint(equalToConstant: M.connectorWidth),
            theirsViewer.leadingAnchor.constraint(equalTo: theirsConnector.trailingAnchor),
            theirsViewer.trailingAnchor.constraint(equalTo: trailingAnchor),
            resultViewer.widthAnchor.constraint(equalTo: oursViewer.widthAnchor),
            theirsViewer.widthAnchor.constraint(equalTo: oursViewer.widthAnchor),
            oursCaption.leadingAnchor.constraint(equalTo: oursViewer.leadingAnchor, constant: inset),
            oursCaption.trailingAnchor.constraint(lessThanOrEqualTo: oursViewer.trailingAnchor, constant: -inset),
            resultCaption.leadingAnchor.constraint(equalTo: resultViewer.leadingAnchor, constant: inset),
            resultCaption.trailingAnchor.constraint(lessThanOrEqualTo: resultViewer.trailingAnchor, constant: -inset),
            theirsCaption.leadingAnchor.constraint(equalTo: theirsViewer.leadingAnchor, constant: inset),
            theirsCaption.trailingAnchor.constraint(lessThanOrEqualTo: theirsViewer.trailingAnchor, constant: -inset),
        ])
        for caption in [oursCaption, resultCaption, theirsCaption] {
            caption.centerYAnchor.constraint(equalTo: topAnchor, constant: M.captionHeight / 2).isActive = true
        }
        for part in [oursViewer, oursConnector, resultViewer, theirsConnector, theirsViewer] as [NSView] {
            part.topAnchor.constraint(equalTo: topAnchor, constant: M.captionHeight).isActive = true
            part.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    private var viewers: [TextViewer] { [oursViewer, resultViewer, theirsViewer] }

    // MARK: Content

    /// Shows the decisions; the result keeps the caret and scroll position while its text is the one already shown, as after typing.
    func show(_ resolution: MergeResolution, sides: ConflictSides, path: String, showsInvisibles: Bool) {
        let model = MergeColumnsModel(resolution)
        self.model = model
        language = SyntaxLanguage(path: path)
        oursCaption.setText(RefString(LocalizedStringResource("conflict.side.ours", defaultValue: "Ours \(sides.ours)", bundle: .module)))
        resultCaption.attributedStringValue = Self.resultCaption(open: resolution.openConflicts)
        theirsCaption.setText(RefString(LocalizedStringResource("conflict.side.theirs", defaultValue: "Theirs \(sides.theirs)", bundle: .module)))
        for column in MergeColumnsModel.Column.allCases {
            let content = content(of: column, in: model, showsInvisibles: showsInvisibles)
            let viewer = viewer(of: column)
            if viewer.content?.document.text == content.document.text { viewer.redecorate(with: content) } else { keepingOffset(of: viewer) { viewer.show(content) } }
        }
        oursConnector.show(model.changes, sides: sides)
        theirsConnector.show(model.changes, sides: sides)
        sync(from: resultViewer)
    }

    /// `show` resets a viewer to the top; a side column whose text did not change keeps its place.
    private func keepingOffset(of viewer: TextViewer, _ body: () -> Void) {
        let offset = viewer.topOffset
        body()
        guard offset > 0 else { return }
        viewer.layoutSubtreeIfNeeded()
        viewer.scroll.contentView.scroll(to: NSPoint(x: 0, y: min(offset, viewer.lastTopOffset)))
        viewer.scroll.reflectScrolledClipView(viewer.scroll.contentView)
    }

    private func content(of column: MergeColumnsModel.Column, in model: MergeColumnsModel, showsInvisibles: Bool) -> TextViewer.Content {
        let raw = model.lines(of: column)
        let carriageReturns = IndexSet(raw.indices.filter { raw[$0].utf8.last == 0x0D })
        let lines = raw.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var decorations: [Int: TextViewerDecoration] = [:]
        func decorate(_ line: Int, wash: NSColor?, gutterWash: NSColor?) {
            var decoration = decorations[line] ?? TextViewerDecoration()
            decoration.wash = wash
            decoration.gutterWash = gutterWash
            decoration.showsInvisibles = showsInvisibles
            decoration.carriageReturn = showsInvisibles && raw[line].hasSuffix("\r")
            decorations[line] = decoration
        }
        /// A hairline above the line where lines are missing, or below the last line at the end; in the connector's edge colour, so the band's outline runs on into the column.
        func placeRule(at line: Int, color: NSColor) {
            guard !raw.isEmpty else { return }
            let rule = color.withAlphaComponent(M.connectorEdge)
            if line < raw.count {
                decorations[line, default: TextViewerDecoration()].ruleAbove = rule
            } else {
                decorations[raw.count - 1, default: TextViewerDecoration()].ruleBelow = rule
            }
        }
        let sideLines = model.sideLines(of: column)
        if let sideLines {
            // A side reads as its diff against the base, in the diff view's colours.
            for (line, row) in sideLines.enumerated() {
                guard let diff = TextViewerDecoration(row.kind.diffKind) else { continue }
                decorate(line, wash: diff.wash, gutterWash: diff.gutterWash)
            }
        } else {
            for change in model.changes {
                if let pending = change.pending {
                    // Not applied yet: the base lines show where the change would land, and how, in its side's colour but quieter than an applied change.
                    let color = Self.color(of: pending.side)
                    for line in change.result {
                        decorate(line, wash: color.withAlphaComponent(M.pendingTint), gutterWash: color.withAlphaComponent(M.lineTint))
                        if pending.kind == .deletion { decorations[line]?.hatch = color.withAlphaComponent(M.hatchTint) }
                    }
                    if pending.kind == .addition { placeRule(at: change.result.lowerBound, color: color) }
                    continue
                }
                guard let tint = change.resultTint else { continue }
                let color = Self.color(of: tint)
                for (offset, line) in change.result.enumerated() {
                    let source = change.resultSources.map { Self.color(of: $0[offset]) } ?? color
                    decorate(line, wash: source.withAlphaComponent(M.lineTint), gutterWash: source.withAlphaComponent(M.gutterTint))
                    if tint == .conflict { decorations[line]?.hatch = color.withAlphaComponent(M.hatchTint) }
                }
                // Lines taken out of the result leave a hairline where they were.
                guard change.result.isEmpty else { continue }
                placeRule(at: change.result.lowerBound, color: color)
            }
        }
        let document = TextDocument(lines: lines, carriageReturns: carriageReturns)
        return TextViewer.Content(document: document, language: language, decoration: { [decorations] in decorations[$0] }, sideColumn: sideLines.map(MergeSideColumn.init))
    }

    private func viewer(of column: MergeColumnsModel.Column) -> TextViewer {
        switch column {
        case .ours: oursViewer
        case .result: resultViewer
        case .theirs: theirsViewer
        }
    }

    private func column(of viewer: TextViewer) -> MergeColumnsModel.Column {
        viewer === oursViewer ? .ours : viewer === theirsViewer ? .theirs : .result
    }

    static func color(of tint: MergeColumnsModel.Tint) -> NSColor {
        switch tint {
        case .ours: Theme.amber
        case .theirs: Theme.indigo
        case .conflict: Theme.magenta
        case .mixed: Theme.slate
        }
    }

    /// "Result · 2 conflicts open".
    private static func resultCaption(open: Int) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.label, .foregroundColor: Theme.inkMuted]
        let caption = NSMutableAttributedString(string: String(localized: "conflict.result", defaultValue: "Result", bundle: .module, comment: "Caption of the middle column: the merge result") + " · ", attributes: attributes)
        let state = open == 0
            ? String(localized: "conflict.counterResolved", defaultValue: "All conflicts resolved", bundle: .module, comment: "Caption of the result column: no conflict is open")
            : String(localized: "conflict.counter", defaultValue: "\(open) conflicts open", bundle: .module, comment: "Caption of the result column: how many conflicts still need a decision")
        caption.append(NSAttributedString(string: state, attributes: [.font: Theme.label, .foregroundColor: open == 0 ? Theme.moss : Theme.magenta]))
        return caption
    }

    private func typed(_ edit: TextEdit) {
        guard let result = model?.result, let document = resultViewer.content?.document else { return }
        // An empty text has no line in the result, where the text view counts one.
        let isWhole = result.isEmpty || document.text.isEmpty
        let removed = isWhole ? 0..<result.count : edit.oldLines
        let lines = document.text.isEmpty ? 0..<0 : isWhole ? 0..<document.lineCount : edit.newLines
        let text = document.text as NSString
        let inserted = lines.map { text.substring(with: document.range(ofLine: $0)) + (document.carriageReturns.contains($0) ? "\r" : "") }
        onEdit?(removed, inserted)
    }

    // MARK: Scrolling

    /// Marks a change as the current one and brings it to a third from the top of the result; the sides follow.
    func select(_ change: Int, scroll: Bool) {
        oursConnector.current = change
        theirsConnector.current = change
        guard scroll, let place = model?.changes.first(where: { $0.index == change }) else { return }
        layoutSubtreeIfNeeded()
        let clip = resultViewer.scroll.contentView
        let target = CGFloat(place.result.lowerBound) * Theme.TextViewer.lineHeight - clip.bounds.height / 3
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(0, target), resultViewer.lastTopOffset)))
        resultViewer.scroll.reflectScrolledClipView(clip)
        sync(from: resultViewer)
    }

    func scrollToTop() {
        layoutSubtreeIfNeeded()
        for viewer in viewers { viewer.scrollToTop(line: 0, resettingSideways: true) }
        sync(from: resultViewer)
    }

    @objc private func scrolled(_ notification: Notification) {
        guard let clip = notification.object as? NSClipView, let viewer = viewers.first(where: { $0.scroll.contentView === clip }) else { return }
        sync(from: viewer)
    }

    /// Moves the other columns to the place that matches `source`'s top line, region by region.
    private func sync(from source: TextViewer) {
        defer { [oursConnector, theirsConnector].forEach { $0.reposition() } }
        guard !isSyncing, let model else { return }
        isSyncing = true
        defer { isSyncing = false }
        let height = Theme.TextViewer.lineHeight
        let line = source.topOffset / height
        for target in viewers where target !== source {
            let y = model.map(line, from: column(of: source), to: column(of: target)) * height
            let clip = target.scroll.contentView
            let clamped = min(max(0, y), target.lastTopOffset)
            guard abs(clip.bounds.minY - clamped) > 0.5 else { continue }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clamped))
            target.scroll.reflectScrolledClipView(clip)
        }
    }

    /// The result's backdrop hatches along x + y + phase with its document offset as phase; the same stripes in `view` need that phase moved by where the backdrop sits.
    private func hatchPhase(in view: NSView) -> CGFloat {
        let backdrop = resultViewer.backdrop
        let documentOffset = -backdrop.convert(NSPoint.zero, from: resultViewer.textView).y
        let origin = view.convert(NSPoint.zero, from: backdrop)
        return documentOffset - origin.x - origin.y
    }

    /// The top of a line of `viewer` in `view`'s coordinates; the line after the last is its bottom.
    private func y(ofLine line: Int, in viewer: TextViewer?, for view: NSView?) -> CGFloat {
        guard let viewer, let view else { return 0 }
        return view.convert(NSPoint(x: 0, y: CGFloat(line) * Theme.TextViewer.lineHeight), from: viewer.textView).y
    }

    override func layout() {
        super.layout()
        [oursConnector, theirsConnector].forEach { $0.reposition() }
    }
}

private extension MergeColumnsModel.LineKind {
    var diffKind: DiffLine.Kind {
        switch self {
        case .context: .context
        case .added: .added
        case .removed: .removed
        }
    }
}

/// A side's line numbers in its own file and the sign of each line against the base, as the diff view shows them; a removed base line has no number.
@MainActor
private final class MergeSideColumn: TextViewerSideColumn {
    private let lines: [MergeColumnsModel.SideLine]

    init(lines: [MergeColumnsModel.SideLine]) {
        self.lines = lines
    }

    var width: CGFloat { Theme.Diff.numberColumn + Theme.Diff.signColumn }

    func draw(line index: Int, in rect: CGRect) {
        guard lines.indices.contains(index) else { return }
        let line = lines[index]
        let font = Theme.mono
        let top = rect.minY + (rect.height - ceil(font.ascender - font.descender + font.leading)) / 2
        if let number = line.number {
            let text = NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: Theme.inkFaint])
            text.draw(at: CGPoint(x: rect.minX + Theme.Diff.numberColumn - Theme.Diff.textInset - text.size().width, y: top))
        }
        let sign = switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
        let tint = line.kind.diffKind.tint ?? Theme.inkMuted
        NSAttributedString(string: sign, attributes: [.font: font, .foregroundColor: tint]).draw(at: CGPoint(x: rect.minX + Theme.Diff.numberColumn + Theme.Diff.textInset / 2, y: top))
    }
}
