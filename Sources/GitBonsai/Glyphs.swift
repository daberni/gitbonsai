import AppKit
import GitBonsaiCore

/// Drawing of the glyphs: SF Symbols for the generic ones, hand-drawn paths on a 24 pt grid for the bonsai family, the laptop, the pencil, wrapped lines and ignored whitespace.
extension Glyph {
    /// The hand-drawn paths are designed on this grid (icons/*.svg) with this stroke, then scaled to the box.
    private static let grid: CGFloat = 24
    private static let gridStroke: CGFloat = 1.6
    /// SF Symbols carry their own padding; at this share of the box they match the drawn glyphs in weight.
    private static let symbolScale: CGFloat = 0.78

    private var symbolName: String? {
        switch self {
        case .check: "checkmark"
        case .cloud: "cloud"
        case .tag: "tag"
        case .document: "doc"
        case .folder: "folder"
        case .star: "star"
        case .lock: "lock"
        case .starFill: "star.fill"
        case .folderNew: "folder.badge.plus"
        case .cloneDown: "arrow.down.circle"
        case .listFlat: "list.bullet"
        case .listTree: "list.bullet.indent"
        case .chevronRight: "chevron.right"
        case .chevronDown: "chevron.down"
        case .plus: "plus"
        case .minus: "minus"
        case .xmark: "xmark"
        case .trash: "trash"
        case .staged: "checkmark.circle"
        case .branch: "arrow.triangle.branch"
        case .warning: "exclamationmark.triangle.fill"
        default: nil
        }
    }

    /// The glyph as a template image, for buttons that tint it themselves.
    @MainActor
    func templateImage(size: CGFloat, accessibilityDescription: String?) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, color: .black, context: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    /// Draws the glyph centred in `rect` (flipped coordinates) in a single color.
    @MainActor
    func draw(in rect: CGRect, color: NSColor, context: CGContext) {
        if let symbolName {
            let pointSize = rect.height * Self.symbolScale
            let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium).applying(.init(paletteColors: [color]))
            guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
            let size = image.size
            let scale = min(rect.width / size.width, rect.height / size.height, 1)
            let target = CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / Self.grid, y: rect.height / Self.grid)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(Self.gridStroke)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        func line(_ points: [(CGFloat, CGFloat)], close: Bool = false) {
            context.beginPath()
            context.move(to: CGPoint(x: points[0].0, y: points[0].1))
            for point in points.dropFirst() { context.addLine(to: CGPoint(x: point.0, y: point.1)) }
            if close { context.closePath() }
            context.strokePath()
        }
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
            context.strokeEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
        }
        func roundedRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) {
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
        }
        switch self {
        case .laptop:
            roundedRect(4.5, 5.5, 15, 10, radius: 1.5)
            line([(2.5, 18.5), (21.5, 18.5)])
        case .bonsaiMain:
            line([(5, 17), (19, 17), (17.6, 21), (6.4, 21)], close: true)
            line([(12, 17), (12, 13), (9.2, 10)])
            line([(12, 13), (14.4, 10.9)])
            ellipse(7.5, 8.5, 3, 2.1); ellipse(14.8, 6.2, 3.4, 2.3); ellipse(16.8, 11, 2.6, 1.8)
        case .bonsaiLinked:
            line([(7, 18), (17, 18), (16, 21), (8, 21)], close: true)
            line([(12, 18), (12, 13), (14.3, 9.2)])
            ellipse(15.5, 7.5, 3.2, 2.2)
        case .bonsaiLocked:
            line([(5, 15), (19, 15), (17.7, 20), (6.3, 20)], close: true)
            line([(5.6, 17.5), (18.4, 17.5)])
            line([(12, 15), (12, 12)])
            ellipse(8, 7.6, 2.8, 2); ellipse(14.6, 6.3, 3, 2.1)
        case .bonsaiDetached:
            line([(8, 10), (16, 10), (16, 19), (14, 21), (10, 21), (8, 19)], close: true)
            line([(8, 14.5), (16, 14.5)])
            line([(12, 16), (12, 6.5)])
            ellipse(15.6, 4.6, 2.6, 1.8)
        case .bonsaiPrunable:
            line([(7, 18), (17, 18), (16, 21), (8, 21)], close: true)
            line([(12, 18), (12, 9)])
            line([(12, 12), (10.2, 8.9)])
            line([(12, 10.5), (14.1, 7.8)])
        case .pencil:
            // Drawn rather than SF Symbols' pencil, whose single-stroke shaft reads too thin next to the other glyphs.
            line([(4, 20), (8.9, 18.6), (20.3, 7.3), (16.7, 3.7), (5.4, 15.1)], close: true)
            line([(14.6, 5.9), (18.1, 9.4)])
        case .stashBowl:
            line([(4, 9), (20, 9)])
            line([(5, 9), (6.2, 16), (8, 17), (16, 17), (17.8, 16), (19, 9)])
            line([(8, 17), (8, 19)]); line([(16, 17), (16, 19)])
        // Lines of text, the second of which turns back at the right edge.
        case .wrapLines:
            line([(3, 5.5), (21, 5.5)]); line([(3, 18.5), (8.5, 18.5)])
            context.beginPath()
            context.move(to: CGPoint(x: 3, y: 12))
            context.addLine(to: CGPoint(x: 17.75, y: 12))
            context.addArc(center: CGPoint(x: 17.75, y: 15.25), radius: 3.25, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            context.addLine(to: CGPoint(x: 12.5, y: 18.5))
            context.strokePath()
            line([(15.1, 15.9), (12.5, 18.5), (15.1, 21.1)])
        // The sign for a space, struck through.
        case .ignoreWhitespace:
            line([(3, 10), (3, 16), (21, 16), (21, 10)])
            line([(6, 20), (18, 4)])
        // Pull requests in the shapes GitHub uses for them: the base branch on the left; the head on the right, its tip pointing back into the base while open, dashed while a draft, crossed out once closed, joined into the base once merged.
        case .pullRequestOpen, .pullRequestDraft, .pullRequestClosed:
            ellipse(6, 5, 2.3, 2.3); ellipse(6, 19, 2.3, 2.3)
            line([(6, 7.3), (6, 16.7)])
            ellipse(18, 19, 2.3, 2.3)
            switch self {
            case .pullRequestOpen:
                context.beginPath()
                context.move(to: CGPoint(x: 18, y: 16.7))
                context.addLine(to: CGPoint(x: 18, y: 9))
                context.addQuadCurve(to: CGPoint(x: 15, y: 6), control: CGPoint(x: 18, y: 6))
                context.addLine(to: CGPoint(x: 11, y: 6))
                context.strokePath()
                line([(13.6, 3.4), (11, 6), (13.6, 8.6)])
            case .pullRequestDraft:
                line([(18, 13.2), (18, 14.8)]); line([(18, 8.4), (18, 10)]); line([(18, 3.6), (18, 5.2)])
            default:
                line([(18, 16.7), (18, 11.5)])
                line([(15.6, 3.6), (20.4, 8.4)]); line([(20.4, 3.6), (15.6, 8.4)])
            }
        case .pullRequestMerged:
            ellipse(6, 5, 2.3, 2.3); ellipse(6, 19, 2.3, 2.3)
            line([(6, 7.3), (6, 16.7)])
            ellipse(18, 13, 2.3, 2.3)
            context.beginPath()
            context.move(to: CGPoint(x: 6, y: 7.3))
            context.addQuadCurve(to: CGPoint(x: 15.7, y: 13), control: CGPoint(x: 6.5, y: 13))
            context.strokePath()
        default:
            break
        }
        context.restoreGState()
    }
}
