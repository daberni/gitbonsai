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
    /// The result as the user typed it, line by line.
    var onEdit: (([String]) -> Void)?

    let oursViewer = TextViewer()
    let resultViewer = TextViewer()
    let theirsViewer = TextViewer()
    let oursConnector = MergeConnectorView(side: .ours)
    let theirsConnector = MergeConnectorView(side: .theirs)
    private let oursCaption = NSTextField(labelWithString: "")
    private let resultCaption = NSTextField(labelWithString: "")
    private let theirsCaption = NSTextField(labelWithString: "")
    private var isSyncing = false
    private(set) var model: MergeColumnsModel?
    private var language: SyntaxLanguage?
    /// Whether the result ends its lines with CR LF; typed lines get the same ending.
    private var resultUsesCarriageReturns = false

    init() {
        super.init(frame: .zero)
        resultViewer.isEditable = true
        resultViewer.onTextChange = { [weak self] text in self?.typed(text) }
        oursViewer.textView.setAccessibilityIdentifier("conflict.column.ours")
        resultViewer.textView.setAccessibilityIdentifier("conflict.column.result")
        theirsViewer.textView.setAccessibilityIdentifier("conflict.column.theirs")
        for connector in [oursConnector, theirsConnector] {
            connector.onAction = { [weak self, side = connector.side] change, action in self?.onAction?(change, side, action) }
        }
        oursConnector.sideY = { [weak self] line in self?.y(ofLine: line, in: self?.oursViewer, for: self?.oursConnector) ?? 0 }
        oursConnector.resultY = { [weak self] line in self?.y(ofLine: line, in: self?.resultViewer, for: self?.oursConnector) ?? 0 }
        theirsConnector.sideY = { [weak self] line in self?.y(ofLine: line, in: self?.theirsViewer, for: self?.theirsConnector) ?? 0 }
        theirsConnector.resultY = { [weak self] line in self?.y(ofLine: line, in: self?.resultViewer, for: self?.theirsConnector) ?? 0 }
        for caption in [oursCaption, resultCaption, theirsCaption] {
            caption.font = Theme.label
            caption.textColor = Theme.inkMuted
            caption.lineBreakMode = .byTruncatingTail
        }
        arrange()
        for viewer in viewers {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: viewer.scroll.contentView)
        }
    }

    required init?(coder: NSCoder) { nil }

    private var viewers: [TextViewer] { [oursViewer, resultViewer, theirsViewer] }

    private func arrange() {
        let parts: [NSView] = [oursCaption, resultCaption, theirsCaption, oursViewer, oursConnector, resultViewer, theirsConnector, theirsViewer]
        for part in parts {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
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

    // MARK: Content

    /// Shows the decisions; the result keeps the caret and scroll position while its text is the one already shown, as after typing.
    func show(_ resolution: MergeResolution, sides: ConflictSides, path: String, showsInvisibles: Bool) {
        let model = MergeColumnsModel(resolution)
        let isFirst = self.model == nil
        self.model = model
        language = SyntaxLanguage(path: path)
        oursCaption.setText(RefString(LocalizedStringResource("conflict.side.ours", defaultValue: "Ours \(sides.ours)", bundle: .module)))
        resultCaption.attributedStringValue = Self.resultCaption(open: resolution.openConflicts)
        theirsCaption.setText(RefString(LocalizedStringResource("conflict.side.theirs", defaultValue: "Theirs \(sides.theirs)", bundle: .module)))
        resultUsesCarriageReturns = model.result.contains { $0.hasSuffix("\r") }
        for column in MergeColumnsModel.Column.allCases {
            let content = content(of: column, in: model, showsInvisibles: showsInvisibles)
            let viewer = viewer(of: column)
            if !isFirst && viewer.content?.document.text == content.document.text { viewer.follow(content) } else { keepingOffset(of: viewer) { viewer.show(content) } }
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
        let carriageReturns = raw.filter { $0.hasSuffix("\r") }.count
        let lines = raw.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var decorations: [Int: TextViewerDecoration] = [:]
        for change in model.changes {
            let tint: MergeColumnsModel.Tint?
            let taken: Bool
            switch column {
            case .ours: (tint, taken) = (change.oursTint, change.oursTaken)
            case .theirs: (tint, taken) = (change.theirsTint, change.theirsTaken)
            case .result: (tint, taken) = (change.resultTint, false)
            }
            guard let tint else { continue }
            let color = Self.color(of: tint)
            for line in change.range(in: column) {
                var decoration = TextViewerDecoration()
                decoration.wash = color.withAlphaComponent(taken ? M.takenTint : M.lineTint)
                decoration.gutterWash = color.withAlphaComponent(M.gutterTint)
                decoration.showsInvisibles = showsInvisibles
                decoration.carriageReturn = showsInvisibles && raw[line].hasSuffix("\r")
                decorations[line] = decoration
            }
        }
        let document = TextDocument(lines: lines, carriageReturns: carriageReturns)
        return TextViewer.Content(document: document, language: language, decorations: decorations)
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
        case .ours: Theme.moss
        case .theirs: Theme.sky
        case .conflict: Theme.persimmon
        case .mixed: Theme.ochre
        }
    }

    /// "Result · 2 conflicts open".
    private static func resultCaption(open: Int) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.label, .foregroundColor: Theme.inkMuted]
        let caption = NSMutableAttributedString(string: String(localized: "conflict.result", defaultValue: "Result", bundle: .module, comment: "Caption of the middle column: the merge result") + " · ", attributes: attributes)
        let state = open == 0
            ? String(localized: "conflict.counterResolved", defaultValue: "All conflicts resolved", bundle: .module, comment: "Caption of the result column: no conflict is open")
            : String(localized: "conflict.counter", defaultValue: "\(open) conflicts open", bundle: .module, comment: "Caption of the result column: how many conflicts still need a decision")
        caption.append(NSAttributedString(string: state, attributes: [.font: Theme.label, .foregroundColor: open == 0 ? Theme.moss : Theme.persimmon]))
        return caption
    }

    private func typed(_ text: String) {
        var lines = text.components(separatedBy: "\n")
        if resultUsesCarriageReturns { lines = lines.map { $0 + "\r" } }
        onEdit?(lines)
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
