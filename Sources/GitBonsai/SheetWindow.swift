import AppKit

/// A sheet window that answers Esc and ⏎ itself when no control took the key, wherever the focus is.
/// Tab follows its controls top to bottom and left to right; setting `initialFirstResponder` would otherwise leave it without a key view loop.
final class SheetWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onReturn: (() -> Void)?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        autorecalculatesKeyViewLoop = true
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    /// ⌘⏎ answers like ⏎ also from a multi-line field, which keeps ⏎ for its own lines.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == KeyCode.return || event.keyCode == KeyCode.keypadEnter
        guard isReturn, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, let onReturn else { return super.performKeyEquivalent(with: event) }
        onReturn()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case KeyCode.escape: onCancel?()
        case KeyCode.return, KeyCode.keypadEnter: onReturn?()
        default: super.keyDown(with: event)
        }
    }
}

extension NSWindow {
    /// Presents this window as a sheet and waits for the modal response.
    func runSheet(on parent: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            parent.beginSheet(self) { continuation.resume(returning: $0) }
        }
    }

    /// Places the window over the middle of `parent`, or of the screen without one.
    func center(on parent: NSWindow?) {
        guard let parent else { return center() }
        setFrameOrigin(NSPoint(x: parent.frame.midX - frame.width / 2, y: parent.frame.midY - frame.height / 2))
    }

    /// Fits the sheet to its content while keeping its top edge fixed.
    func fitSheetToContent(animate: Bool = false) {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        var frame = frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize))
        frame.origin = NSPoint(x: self.frame.minX, y: self.frame.maxY - frame.height)
        setFrame(frame, display: true, animate: animate)
    }

    func endSheet(with response: NSApplication.ModalResponse) {
        sheetParent?.endSheet(self, returnCode: response)
    }
}
