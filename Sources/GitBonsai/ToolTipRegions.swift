import AppKit

/// Tooltips for regions of a custom-drawn view, such as the full text of a name the view cuts off, as `allowsExpansionToolTips` gives an `NSTextField`.
/// The view's own `toolTip` stays untouched, since only the regions this object added are replaced.
@MainActor
final class ToolTipRegions {
    struct Region: Equatable {
        let rect: CGRect
        let text: String
    }

    /// AppKit keeps tooltip owners unretained, so the owners live here until the regions change.
    private final class Owner: NSObject, NSViewToolTipOwner {
        let text: String
        init(_ text: String) { self.text = text }
        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String { text }
    }

    private var tags: [NSView.ToolTipTag] = []
    private var owners: [Owner] = []
    private(set) var regions: [Region] = []

    /// Replaces the regions this object installed on the view; unchanged regions cost nothing.
    func set(_ regions: [Region], on view: NSView) {
        guard regions != self.regions else { return }
        tags.forEach(view.removeToolTip)
        owners = regions.map { Owner($0.text) }
        tags = zip(regions, owners).map { view.addToolTip($0.rect, owner: $1, userData: nil) }
        self.regions = regions
    }

    /// Whether the text is wider than the room it is drawn in.
    static func isCut(_ text: NSAttributedString, width: CGFloat) -> Bool {
        ceil(text.size().width) > width
    }
}
