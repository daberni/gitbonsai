import AppKit

extension NSTableView {
    /// Shows only the rows, edge to edge and without a background of their own.
    func usePlainRows() {
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        backgroundColor = .clear
    }
}

extension NSScrollView {
    /// Scrolls vertically over whatever lies behind, without the insets AppKit adds under a title bar or in a popover's safe area.
    func useTransparentVerticalScrolling() {
        drawsBackground = false
        hasVerticalScroller = true
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
    }

    func scrollToTop() {
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }
}
