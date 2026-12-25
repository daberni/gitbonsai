import AppKit
import GitBonsaiCore
import Foundation

/// Draws the names of a `RefString` as small pills inside text: the history's ref pill in miniature, with its glyph, in the colour of its kind.
@MainActor
enum RefText {
    private typealias M = Theme.RefText

    /// `color` nil leaves the text colour to the control, so a menu draws disabled and highlighted rows its own way. `appearance` fixes the pills' colours for a control that draws them outside its own appearance.
    /// `lineWidth` lets a name take a whole line of wrapping text; without it a name is cut at `Theme.RefText.maxNameWidth`.
    static func attributed(_ string: RefString, font: NSFont, color: NSColor? = nil, appearance: NSAppearance? = nil, lineWidth: CGFloat? = nil) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var base: [NSAttributedString.Key: Any] = [.font: font]
        if let color { base[.foregroundColor] = color }
        let parts = string.parts
        for (index, part) in parts.enumerated() {
            switch part {
            case .text(let text):
                result.append(NSAttributedString(string: text, attributes: base))
            case .name(let name, let kind):
                // The name goes in once more as text too small and clear to see, before its pill: the control's plain text then reads
                // "develop auschecken" instead of "￼ auschecken", so type-select in menus, VoiceOver and copying keep the name.
                result.append(NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: M.hiddenSize), .foregroundColor: NSColor.clear]))
                result.append(pill(name, kind: kind, font: font, appearance: appearance, maxNameWidth: maxNameWidth(at: index, of: parts, font: font, lineWidth: lineWidth)))
            }
        }
        return result
    }

    /// The width of `string` on one line with every name in full.
    static func fullWidth(_ string: RefString, font: NSFont) -> CGFloat {
        ceil(attributed(string, font: font, lineWidth: .greatestFiniteMagnitude).size().width)
    }

    /// Whether `attributed` cuts one of the names, so the text needs a tooltip.
    static func cutsNames(_ string: RefString, font: NSFont, lineWidth: CGFloat) -> Bool {
        let parts = string.parts
        return parts.enumerated().contains { index, part in
            guard case .name(let name, let kind) = part else { return false }
            return width(name, font: textFont(kind, like: font)) > maxNameWidth(at: index, of: parts, font: font, lineWidth: lineWidth)
        }
    }

    /// The first name stays beside the words before it, as in "Delete feature/…", instead of leaving a gap by wrapping, unless they leave it less than `Theme.RefText.maxNameWidth`; any other name may fill a line of its own.
    private static func maxNameWidth(at index: Int, of parts: [RefString.Part], font: NSFont, lineWidth: CGFloat?) -> CGFloat {
        guard let lineWidth, case .name(_, let kind) = parts[index] else { return M.maxNameWidth }
        // The punctuation right after the pill would otherwise wrap onto a line of its own.
        var punctuation = ""
        if index + 1 < parts.count, case .text(let text) = parts[index + 1] { punctuation = String(text.prefix { !$0.isWhitespace }) }
        let metrics = PillMetrics(kind, like: font)
        let ownLine = lineWidth - metrics.textInset - metrics.trailingPadding - width(punctuation, font: font)
        guard index == 1, case .text(let lead) = parts[0] else { return ownLine }
        let besideLead = ownLine - width(lead, font: font)
        return besideLead >= M.maxNameWidth ? besideLead : ownLine
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The plain text of a control that shows a `RefString`, without the pills' attachment characters.
    nonisolated static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    private static func pill(_ name: String, kind: RefKind, font: NSFont, appearance: NSAppearance?, maxNameWidth: CGFloat) -> NSAttributedString {
        let metrics = PillMetrics(kind, like: font)
        let image = pillImage(name, kind: kind, metrics: metrics, appearance: appearance, maxNameWidth: maxNameWidth)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -metrics.baselineFromBottom, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    /// One pill's measurements: its text has the size of the text around it, and height, glyph and padding follow from that size, so a pill in a menu, an alert or the command bar reads like its line.
    @MainActor struct PillMetrics {
        let textFont: NSFont
        let lineHeight: CGFloat
        let height: CGFloat
        let glyph: CGFloat
        let padding: CGFloat
        let glyphGap: CGFloat
        let trailingPadding: CGFloat

        init(_ kind: RefKind, like font: NSFont) {
            let size = font.pointSize
            textFont = RefText.textFont(kind, like: font)
            lineHeight = ceil(textFont.ascender - textFont.descender + textFont.leading)
            height = lineHeight + ceil(size * M.extraHeight)
            glyph = height - 2 * round(size * M.glyphInset)
            padding = round(size * M.padding)
            glyphGap = round(size * M.glyphGap)
            trailingPadding = round(size * M.trailingPadding)
        }

        var textInset: CGFloat { padding + glyph + glyphGap }
        /// Top of the text line inside a one-line pill.
        var textTop: CGFloat { (height - lineHeight) / 2 }
        /// The pill text's baseline above the pill's bottom edge; placing the pill this far below the line's baseline aligns both texts.
        var baselineFromBottom: CGFloat { height - textTop - textFont.ascender }
    }

    /// A word such as "Default" in the muted pill of the settings lists, without a glyph, for a menu item's marker.
    static func marker(_ text: String, font: NSFont) -> NSAttributedString {
        let metrics = PillMetrics(.branch, like: font)
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.textFont, .foregroundColor: Theme.ink]
        let textWidth = ceil((text as NSString).size(withAttributes: attributes).width)
        let size = CGSize(width: textWidth + 2 * metrics.trailingPadding, height: metrics.height)
        let image = NSImage(size: size, flipped: true) { rect in
            Theme.inkMuted.mixed(into: Theme.surface0, fraction: Theme.Pill.tint.plain).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            (text as NSString).draw(at: CGPoint(x: metrics.trailingPadding, y: metrics.textTop), withAttributes: attributes)
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -metrics.baselineFromBottom, width: size.width, height: size.height)
        let result = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: M.hiddenSize), .foregroundColor: NSColor.clear])
        result.append(NSAttributedString(attachment: attachment))
        return result
    }

    static func textFont(_ kind: RefKind, like font: NSFont) -> NSFont {
        switch kind {
        case .commit, .path: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .medium)
        default: NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
        }
    }

    static func color(_ kind: RefKind) -> NSColor {
        switch kind {
        case .branch: Theme.moss
        case .remoteBranch, .remote: Theme.sky
        case .tag: Theme.ochre
        case .worktree, .mainWorktree: Theme.clay
        case .commit, .path, .stash: Theme.inkMuted
        }
    }

    private static func pillImage(_ name: String, kind: RefKind, metrics: PillMetrics, appearance: NSAppearance?, maxNameWidth: CGFloat) -> NSImage {
        let text = truncatedMiddle(name, font: metrics.textFont, maxWidth: maxNameWidth)
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.textFont, .foregroundColor: Theme.ink]
        let textWidth = ceil((text as NSString).size(withAttributes: attributes).width)
        let glyph = metrics.glyph
        let size = CGSize(width: metrics.textInset + textWidth + metrics.trailingPadding, height: metrics.height)
        // Drawn on demand, so the colours resolve for the appearance the pill is shown in.
        return NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            (appearance ?? .currentDrawing()).performAsCurrentDrawingAppearance {
                color(kind).mixed(into: Theme.surface0, fraction: Theme.Pill.tint.plain).setFill()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
                let glyphRect = CGRect(x: metrics.padding, y: (rect.height - glyph) / 2, width: glyph, height: glyph)
                drawGlyph(kind, in: glyphRect, context: context)
                (text as NSString).draw(at: CGPoint(x: metrics.textInset, y: metrics.textTop), withAttributes: attributes)
            }
            return true
        }
    }

    static func drawGlyph(_ kind: RefKind, in rect: CGRect, context: CGContext) {
        if let glyph = Glyph.pill(kind) {
            glyph.draw(in: rect, color: Theme.ink, context: context)
            return
        }
        // The graph's commit node, small: a ring.
        context.setStrokeColor(Theme.ink.cgColor)
        context.setLineWidth(M.commitRing)
        context.strokeEllipse(in: rect.insetBy(dx: rect.width * M.commitInset, dy: rect.height * M.commitInset))
    }

    /// Cuts the middle out of a name wider than `maxWidth`, keeping its start (feature/) and its distinguishing end.
    private static func truncatedMiddle(_ name: String, font: NSFont, maxWidth: CGFloat) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        guard (name as NSString).size(withAttributes: attributes).width > maxWidth else { return name }
        let characters = Array(name)
        var keep = characters.count - 1
        while keep > 2 {
            let head = keep / 2
            let candidate = String(characters[..<head]) + "…" + String(characters[(characters.count - (keep - head))...])
            if (candidate as NSString).size(withAttributes: attributes).width <= maxWidth { return candidate }
            keep -= 1
        }
        return "…"
    }
}

extension NSMenuItem {
    /// Shows `title` with its names as pills; VoiceOver gets the plain sentence.
    @MainActor func setTitle(_ title: RefString) {
        self.title = title.plain
        guard title.containsNames else {
            // A pill title set before would otherwise stay on screen over the plain one.
            attributedTitle = nil
            return
        }
        attributedTitle = RefText.attributed(title, font: NSFont.menuFont(ofSize: 0))
        setAccessibilityLabel(title.plain)
    }

    @MainActor func setTitle(_ title: LocalizedStringResource) { setTitle(RefString(title)) }

    /// Shows `title` followed by `marker`, such as "Default", as a pill.
    @MainActor func setTitle(_ title: RefString, marker: String) {
        let font = NSFont.menuFont(ofSize: 0)
        self.title = title.plain + " " + marker
        let text = NSMutableAttributedString(attributedString: RefText.attributed(title, font: font))
        text.append(NSAttributedString(string: " ", attributes: [.font: font]))
        text.append(RefText.marker(marker, font: font))
        attributedTitle = text
        setAccessibilityLabel(self.title)
    }

    /// The title as a person reads it, without the pills' attachment characters; what tests match entries by.
    var plainTitle: String { RefText.plain(title) }
}

extension NSTextField {
    /// Shows `text` in the field's font and colour, its names as pills. With `lineWidth`, the width the field wraps at, a name may fill a line, and the tooltip carries the text when one is cut even so.
    @MainActor func setText(_ text: RefString, lineWidth: CGFloat? = nil) {
        guard text.containsNames, let font else {
            stringValue = text.plain
            return
        }
        let rendered = NSMutableAttributedString(attributedString: RefText.attributed(text, font: font, color: textColor, lineWidth: lineWidth))
        if let lineWidth { toolTip = RefText.cutsNames(text, font: font, lineWidth: lineWidth) ? text.plain : nil }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = lineBreakMode
        // A pill is as tall as its line, so pills on wrapped lines would touch.
        paragraph.lineSpacing = Theme.RefText.lineSpacing
        rendered.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: rendered.length))
        attributedStringValue = rendered
    }

    @MainActor func setText(_ text: LocalizedStringResource) { setText(RefString(text)) }
}
