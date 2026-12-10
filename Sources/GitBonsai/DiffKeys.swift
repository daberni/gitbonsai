import AppKit

/// Which hunk the diff's single-key commands step to and act on.
enum HunkNavigation {
    /// The hunk `j` (forward) or `k` goes to. Without a current hunk the first press marks the hunk at the top of the view; past either end there is none.
    static func target(current: Int?, top: Int, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current < count else { return min(max(top, 0), count - 1) }
        let next = forward ? current + 1 : current - 1
        return (0..<count).contains(next) ? next : nil
    }

    /// The same file read again, such as after staging the current hunk: the mark stays at its place, so the hunk that moved up into it is next; past the last hunk it falls back to the new last one.
    static func kept(current: Int?, count: Int) -> Int? {
        guard let current, count > 0 else { return nil }
        return min(current, count - 1)
    }
}

/// The root view of a diff. The single-key commands run only while the focus is inside the diff of the history pane and not in a field that takes typing, such as the find bar.
final class DiffRootView: NSView {
    /// A file within the stack of files takes no single-key commands.
    var takesKeys = true
    /// Runs a single key typed while the focus is inside the diff; false leaves the key to AppKit.
    var onKey: ((String) -> Bool)?

    /// The keys come up the responder chain from the focused hunk text or the hunk stack; a field that takes typing never passes them on.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty, takesKeys, let key = event.charactersIgnoringModifiers, onKey?(key) == true else { return super.keyDown(with: event) }
    }

    /// The diff whose view or one of its descendants has the focus in `window`, nil while a text field edits or the focus is elsewhere.
    @MainActor
    static func focused(in window: NSWindow?) -> DiffRootView? {
        guard var view = window?.firstResponder as? NSView else { return nil }
        if let text = view as? NSTextView, text.isEditable { return nil }
        while true {
            if let root = view as? DiffRootView { return root.takesKeys ? root : nil }
            guard let parent = view.superview else { return nil }
            view = parent
        }
    }
}
