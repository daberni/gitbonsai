import GitBonsaiCore
import AppKit

/// Parts that the clone sheet, the branch and remote sheets and the action forms share.
@MainActor
enum SheetSupport {
    /// A caption above its control, the control as wide as the row, whose width the form sets.
    static func captionRow(_ label: LocalizedStringResource, control: NSView) -> NSStackView {
        let caption = NSTextField(labelWithString: label.text)
        caption.font = Theme.caption
        caption.textColor = Theme.inkMuted
        let row = NSStackView(views: [caption, control])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = Theme.ActionSheet.labelSpacing
        control.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        return row
    }

    /// A caption above its control and, when given, the control's message below.
    static func field(caption: String, control: NSView, message: NSView?) -> NSView {
        let label = NSTextField(labelWithString: caption)
        label.font = Theme.caption
        label.textColor = Theme.inkMuted
        return column([label, control] + [message].compactMap { $0 }, spacing: Theme.TextField.captionGap)
    }

    /// A vertical stack whose views take its full width, except checkboxes, which keep their box next to their title.
    static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for view in views where !(view is Checkbox) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    /// The window of a form that sizes itself; Esc and ⏎ reach the form wherever the focus is.
    static func window(for form: NSViewController, title: String, onCancel: @escaping () -> Void, onReturn: @escaping () -> Void) -> SheetWindow {
        let width = Theme.FormSheet.width
        let window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: width, height: width)), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        window.contentViewController = form
        window.title = title
        window.onCancel = onCancel
        window.onReturn = onReturn
        window.fitSheetToContent()
        return window
    }

    /// Shows what is wrong with `input` in the label below it, or hides the label.
    static func show(_ message: RefString?, in label: NSTextField, below input: TextInput) {
        if let message { label.setText(message) }
        input.isInvalid = message != nil
        guard label.isHidden != (message == nil) else { return }
        label.isHidden = message == nil
        label.window?.fitSheetToContent()
    }

    /// A save panel on `window` that picks a new folder's place and name, starting at `directory` with `name` filled in.
    static func chooseFolder(title: String, directory: URL, name: String, on window: NSWindow, then chosen: @escaping (URL) -> Void) {
        let panel = savePanel(title: title)
        panel.prompt = String(localized: "common.choose", defaultValue: "Choose", bundle: .module)
        panel.directoryURL = directory
        panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            chosen(url)
        }
    }

    /// A save panel on `window` for a file to write, with `name` suggested; nil when cancelled.
    static func chooseFile(title: String, name: String, on window: NSWindow) async -> URL? {
        let panel = savePanel(title: title)
        panel.nameFieldStringValue = name
        let response = await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.url : nil
    }

    private static func savePanel(title: String) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = title
        panel.canCreateDirectories = true
        return panel
    }
}
