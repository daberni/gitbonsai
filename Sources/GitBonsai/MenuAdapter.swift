import GitBonsaiCore
import AppKit

/// Turns menu data into `NSMenuItem`s: non-empty groups with a separator between neighbours.
@MainActor
enum MenuAdapter {
    static func items(_ groups: [[MenuEntry]]) -> [NSMenuItem] {
        groups.filter { !$0.isEmpty }.enumerated().flatMap { offset, group in (offset > 0 ? [NSMenuItem.separator()] : []) + group.map(item) }.pairingAlternates()
    }

    /// A menu that keeps the entries' own enabled state instead of asking targets.
    static func menu(_ groups: [[MenuEntry]]) -> NSMenu { menu(items: items(groups)) }

    /// The same for items that are there already.
    static func menu(items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    static func item(_ entry: MenuEntry) -> NSMenuItem {
        let item: NSMenuItem
        switch entry.content {
        case .action(let action):
            item = entry.isEnabled ? ActionMenuItem(entry.title, handler: action) : NSMenuItem(title: entry.title.plain, action: nil, keyEquivalent: "")
        case .submenu(let groups):
            item = NSMenuItem(title: entry.title.plain, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            items(groups).forEach(submenu.addItem)
            item.submenu = submenu
        case .command, .selector, .system:
            // Menu bar entries need the menu bar's target; `MainMenu` makes those.
            item = NSMenuItem(title: entry.title.plain, action: nil, keyEquivalent: "")
        }
        if let marker = entry.marker { item.setTitle(entry.title, marker: marker) } else { item.setTitle(entry.title) }
        item.isEnabled = entry.isEnabled
        item.toolTip = entry.disabledReason ?? entry.toolTip
        if let shortcut = entry.shortcut {
            item.keyEquivalent = shortcut.key
            item.keyEquivalentModifierMask = shortcut.modifiers
        }
        if entry.isChecked { item.state = .on }
        if entry.isOptionAlternate {
            item.keyEquivalentModifierMask = .option
            item.isAlternate = true
        }
        return item
    }
}

private extension Array where Element == NSMenuItem {
    /// AppKit pairs an alternate with the item before it only when that item's modifiers differ, so the plain one gets none.
    func pairingAlternates() -> [NSMenuItem] {
        for (index, item) in enumerated() where item.isAlternate && index > 0 {
            self[index - 1].keyEquivalentModifierMask = []
        }
        return self
    }
}

@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    convenience init(_ title: LocalizedStringResource, handler: @escaping () -> Void) {
        self.init(RefString(title), handler: handler)
    }

    init(_ title: RefString, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title.plain, action: #selector(fire), keyEquivalent: "")
        target = self
        setTitle(title)
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() {
        Log.command.info("menu item \(self.title, privacy: .private)")
        handler()
    }
}
