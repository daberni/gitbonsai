import GitBonsaiCore
import AppKit

/// A history row's ref pills at full length, floating above the rows like a popover. It is a subview of the table, so it shares the rows' coordinates and never moves them.
/// Only the card itself takes clicks; the shadow margin around it lets them through to the rows.
final class RefOverlayView: NSView, PointerOverlay {
    struct Content {
        let row: Int
        let pills: [PillModel]
        let strand: NSColor
        /// The drawn card, in the table's coordinates.
        let card: CGRect
        /// Each pill and the width its name gets, in the table's coordinates.
        let placements: [RefPills.Placement]
        let isWrapped: Bool
    }

    var content: Content? {
        didSet {
            if let content { frame = content.card.insetBy(dx: -Theme.RefOverlay.shadowMargin, dy: -Theme.RefOverlay.shadowMargin) }
            needsDisplay = true
        }
    }
    var onPress: ((NSEvent) -> Void)?
    var makeMenu: ((NSEvent) -> NSMenu?)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let content else { return nil }
        return content.card.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onPress?(event) }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?(event) }

    override func draw(_ dirtyRect: NSRect) {
        guard let content, let context = NSGraphicsContext.current?.cgContext else { return }
        typealias O = Theme.RefOverlay
        let origin = frame.origin
        let card = content.card.offsetBy(dx: -origin.x, dy: -origin.y)
        let path = CGPath(roundedRect: card.insetBy(dx: Theme.Stroke.hairline / 2, dy: Theme.Stroke.hairline / 2), cornerWidth: O.radius, cornerHeight: O.radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -O.shadowOffset), blur: O.shadowBlur, color: O.shadow.cgColor)
        context.setFillColor(Theme.surface0.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
        // A neutral ground even on the selected row, so the card reads as a popover and not as part of the selection.
        context.setFillColor(Theme.ink.withAlphaComponent(Theme.Wash.hover).cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(Theme.hairline.cgColor)
        context.setLineWidth(Theme.Stroke.hairline)
        context.addPath(path)
        context.strokePath()
        for placement in content.placements {
            RefPills.draw(content.pills[placement.index], in: placement.rect.offsetBy(dx: -origin.x, dy: -origin.y), textWidth: placement.textWidth, strand: content.strand, context: context)
        }
    }

    /// Lays the pills out at full length, a pill with a pull request on two lines with its number and title below the name. A line that fits stays in place: right-aligned where the row's pills end, in the row's order, growing leftwards and over the graph when the label column is too narrow.
    /// A line wider than `maxWidth` or the visible area becomes a card with one pill per line, most important label first. Both anchor their first line to the row and open downwards, or upwards near the bottom.
    static func layout(_ pills: [PillModel], row: Int, rowRect: CGRect, anchorRight: CGFloat, anchorLeft: CGFloat? = nil, visible: CGRect, strand: NSColor) -> Content {
        typealias O = Theme.RefOverlay
        typealias P = Theme.Pill
        let sizes = pills.map(RefPills.expandedSize)
        let naturals = pills.map(RefPills.naturalWidth)
        let minX = visible.minX + O.edgeInset
        let maxRight = visible.maxX - O.edgeInset
        let limit = min(O.maxWidth, maxRight - minX)
        let spacing = P.spacing * CGFloat(max(pills.count - 1, 0))
        // Whether the names fit on one line decides the layout; a pull request's second line is cut to the room left instead.
        let naturalLine = naturals.reduce(0, +) + spacing + 2 * O.padding
        let isWrapped = naturalLine > limit
        let inner = limit - 2 * O.padding
        // A line starts where the row's leftmost pill starts, so names cut short in the row grow rightwards; with labels left out of the row it starts where they all would.
        let lineLeft = anchorLeft.map { $0 - O.padding } ?? min(anchorRight + O.padding, maxRight) - naturalLine

        // Each pill's frame relative to the card's inner top-left corner.
        var frames: [CGRect] = []
        if isWrapped {
            // One pill per line: a list keeps each pill where the eye finds it, unlike a wrapped paragraph.
            var y: CGFloat = 0
            for size in sizes {
                frames.append(CGRect(x: 0, y: y, width: min(size.width, inner), height: size.height))
                y += size.height + O.lineSpacing
            }
        } else {
            var room = max(min(O.maxWidth, maxRight - max(lineLeft, visible.minX)) - naturalLine, 0)
            var x: CGFloat = 0
            var placed = Array(repeating: CGRect.zero, count: sizes.count)
            for index in sizes.indices.reversed() {
                let extra = min(sizes[index].width - naturals[index], room)
                room -= extra
                placed[index] = CGRect(x: x, y: 0, width: naturals[index] + extra, height: sizes[index].height)
                x += placed[index].width + P.spacing
            }
            frames = placed
        }
        // As wide as its longest line, so short lines leave no empty band on the right.
        let width = (frames.map(\.maxX).max() ?? 0) + 2 * O.padding
        let height = (frames.map(\.maxY).max() ?? P.height) + 2 * O.padding
        let anchoredLeft = isWrapped ? min(anchorRight + O.padding, maxRight) - width : lineLeft
        // Anchored to the row's pills, the card may reach the history's edge: keeping its inset there would move the names.
        let floor = anchorLeft == nil ? minX : visible.minX
        let left = max(min(anchoredLeft, maxRight - width), floor)
        // A single line keeps its first line exactly on the row's pills, even at the view's edges; only a card opens upwards near the bottom and stays inside the view.
        var top = rowRect.midY - P.height / 2 - O.padding
        if isWrapped {
            if top + height > visible.maxY - O.edgeInset { top = rowRect.midY + P.height / 2 + O.padding - height }
            top = max(top, visible.minY + O.edgeInset)
        }
        let card = CGRect(x: left, y: top, width: width, height: height)
        let placements = frames.enumerated().map { index, frame in
            let rect = frame.offsetBy(dx: card.minX + O.padding, dy: card.minY + O.padding)
            return RefPills.Placement(index: index, rect: rect, textWidth: rect.width - RefPills.chrome(pills[index]), isTruncated: rect.width < naturals[index])
        }
        return Content(row: row, pills: pills, strand: strand, card: card, placements: placements, isWrapped: isWrapped)
    }
}
