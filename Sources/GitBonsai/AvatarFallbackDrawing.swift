import GitBonsaiCore
import AppKit
import Avatars

@MainActor
enum AvatarFallbackDrawing {
    /// Draws inside the ring whose outer bounds are `rect`, where a picture would go; the caller draws background and ring.
    static func draw(email: String, initials: String, style: AvatarFallbackStyle, font: NSFont, in rect: CGRect, ring: CGFloat, context: CGContext) {
        let inner = rect.insetBy(dx: ring + Theme.Avatar.ringGap, dy: ring + Theme.Avatar.ringGap)
        let tint = Theme.strand(AvatarFallback(email: email, palette: Theme.strandCount).tint)
        switch style {
        case .initials:
            drawText(initials, font: font, color: Theme.inkMuted, center: CGPoint(x: rect.midX, y: rect.midY))
        case .tintedInitials:
            context.setFillColor(tint.withAlphaComponent(Theme.Avatar.tintAlpha).cgColor)
            context.fillEllipse(in: inner)
            drawText(initials, font: font, color: tint, center: CGPoint(x: rect.midX, y: rect.midY))
        }
    }

    private static func drawText(_ string: String, font: NSFont, color: NSColor, center: CGPoint) {
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        let size = text.size()
        text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }
}

/// The stand-in for an author without avatar, derived from the address so it looks the same in every repository and the detail panel.
enum AvatarFallbackStyle {
    /// Muted initials on the node's background; the only stand-in with "Initials only".
    case initials
    /// Initials in a palette colour picked by the address hash, on a wash of the same colour; drawn while pictures are shown.
    case tintedInitials
}
