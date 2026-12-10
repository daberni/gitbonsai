import GitBonsaiCore
import AppKit

/// The main window, which takes the tab switching keys before any view sees them.
/// Tables, outlines and text views move the key view on ⌃⇥ in `keyDown`, and ⇧⌘] and ⇧⌘[ work unlisted beside the menu's ⌃⇥ and ⌃⇧⇥, as in Safari, so the window catches all four itself.
final class TabSwitchingWindow: NSWindow {
    /// Called with true for the next tab; returns false to leave the event to AppKit.
    var onSwitchTab: ((Bool) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if let forward = Self.tabSwitch(event), onSwitchTab?(forward) == true { return }
        super.sendEvent(event)
    }

    /// True for ⌃⇥ and ⇧⌘], false for ⌃⇧⇥ and ⇧⌘[, nil for any other event.
    static func tabSwitch(_ event: NSEvent) -> Bool? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == KeyCode.tab {
            switch modifiers {
            case .control: return true
            case [.control, .shift]: return false
            default: return nil
            }
        }
        guard modifiers == [.command, .shift] else { return nil }
        switch event.charactersIgnoringModifiers {
        case "}", "]": return true
        case "{", "[": return false
        default: return nil
        }
    }
}
