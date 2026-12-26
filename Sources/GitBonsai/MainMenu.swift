import GitBonsaiCore
import System
import AppKit

/// The menu bar, generated from the command registry: every git and window action is a `CommandSpec` and runs the same `Command` as the command bar, with the same shortcut and enabled state.
/// Only what AppKit itself implements (text editing, Hide, Services, Minimize, Full Screen) stays a plain selector. AppKit asks for an update before it opens a menu and before it matches a key equivalent; enabling goes through the target's `validateMenuItem`.
@MainActor
final class MainMenu: NSObject, NSMenuDelegate {
    enum Entry {
        /// Always listed; disabled from its spec while the tab offers no such command, as in the empty tab.
        case command(CommandSpec)
        /// A command that turns something on or off. The title names what is on, with a checkmark while it is, where the command bar names the command by what it does.
        case toggle(CommandSpec, title: LocalizedStringResource)
        /// Every command whose id starts with the prefix and is not placed on its own elsewhere: per remote, per pull mode, the running operation.
        case family(String)
        /// An action AppKit implements, sent along the responder chain.
        case standard(LocalizedStringResource, Selector, CommandShortcut?)
        case separator
        case recent
        case services
        case commandBar

        /// The one command the entry stands for; nil for families and AppKit's own entries.
        var spec: CommandSpec? {
            switch self {
            case .command(let spec), .toggle(let spec, _): spec
            default: nil
            }
        }
    }

    struct Section {
        /// The menus AppKit fills itself: the window list and the help search.
        enum Role {
            case plain, window, help
        }

        let title: LocalizedStringResource
        var role: Role = .plain
        let entries: [Entry]
    }

    /// Ids placed on their own somewhere; a family leaves them out.
    private static let placedIDs: Set<String> = Set(sections.flatMap(\.entries).compactMap(\.spec?.id))

    private let commands: () -> [Command]
    /// The ids of the commands whose `toggle` entries are on now.
    private let checkedCommands: () -> Set<String>
    private let recents: () -> [FilePath]
    private weak var target: AnyObject?
    private let runAction: Selector
    private let commandBarAction: Selector
    private let openRecentAction: Selector
    private var menus: [ObjectIdentifier: Section] = [:]
    private let recentMenu = NSMenu(title: String(localized: "menu.file.openRecent", defaultValue: "Open Recent", bundle: .module))

    /// `target` receives `runAction` with the command id as the item's `representedObject`, `commandBarAction`, and `openRecentAction` with the path as `representedObject`.
    init(target: AnyObject, runAction: Selector, commandBarAction: Selector, openRecentAction: Selector, commands: @escaping () -> [Command], checkedCommands: @escaping () -> Set<String>, recents: @escaping () -> [FilePath]) {
        self.target = target
        self.openRecentAction = openRecentAction
        self.runAction = runAction
        self.commandBarAction = commandBarAction
        self.commands = commands
        self.checkedCommands = checkedCommands
        self.recents = recents
        super.init()
        recentMenu.delegate = self
    }

    /// Builds the menu bar and hands the Services, Window and Help menus to AppKit.
    func install() {
        let bar = NSMenu()
        for section in Self.sections {
            let title = section.title.text
            let menu = NSMenu(title: title)
            menu.delegate = self
            menus[ObjectIdentifier(menu)] = section
            for item in items(for: section, commands: [:], order: []) { menu.addItem(item) }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            bar.addItem(holder)
            switch section.role {
            case .window: NSApp.windowsMenu = menu
            case .help: NSApp.helpMenu = menu
            case .plain: break
            }
        }
        NSApp.mainMenu = bar
    }

    // MARK: NSMenuDelegate

    /// A section with families is rebuilt, since its entries change with the remotes or the running operation; the others keep their items, so AppKit's window list and submenus stay, and only take the commands' current titles and the checkmarks.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu { return fillRecents() }
        guard let section = menus[ObjectIdentifier(menu)] else { return }
        let live = commands()
        let checked = checkedCommands()
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if Self.isRebuilt(section) {
            menu.removeAllItems()
            for item in items(for: section, commands: byID, order: live.map(\.id)) { menu.addItem(item) }
            return
        }
        for item in menu.items {
            guard let id = item.representedObject as? String, let entry = section.entries.first(where: { $0.spec?.id == id }) else { continue }
            if case .command(let spec) = entry { item.title = byID[id]?.title ?? spec.title.text }
            if case .toggle = entry { item.state = checked.contains(id) ? .on : .off }
            item.toolTip = byID[id]?.disabledReason
        }
    }

    private static func isRebuilt(_ section: Section) -> Bool {
        section.entries.contains { entry in
            switch entry {
            case .family: true
            default: false
            }
        }
    }

    // MARK: Entries

    /// A section's entries as data, in groups between its separators: commands with the tab's current titles, shortcuts and disabled reasons; families only as far as the tab offers them.
    static func groups(for section: Section, commands: [String: Command], order: [String]) -> [[MenuEntry]] {
        var groups: [[MenuEntry]] = [[]]
        func add(_ entry: MenuEntry) { groups[groups.count - 1].append(entry) }
        for entry in section.entries {
            switch entry {
            case .command(let spec):
                add(commands[spec.id].map(Self.entry(for:)) ?? Self.entry(title: spec.title.text, id: spec.id, shortcut: spec.shortcut))
            case .toggle(let spec, let title):
                var item = Self.entry(title: title.text, id: spec.id, shortcut: spec.shortcut)
                item.disabledReason = commands[spec.id]?.disabledReason
                add(item)
            case .family(let prefix):
                order.filter { $0.hasPrefix(prefix) && !Self.placedIDs.contains($0) }.compactMap { commands[$0] }.forEach { add(Self.entry(for: $0)) }
            case .standard(let title, let action, let shortcut):
                var item = MenuEntry(RefString(title), content: .selector(action))
                item.shortcut = shortcut
                add(item)
            case .separator:
                groups.append([])
            case .recent:
                add(MenuEntry(RefString(verbatim: String(localized: "menu.file.openRecent", defaultValue: "Open Recent", bundle: .module)), content: .system(.recent)))
            case .services:
                add(MenuEntry(RefString(verbatim: String(localized: "menu.app.services", defaultValue: "Services", bundle: .module, comment: "The Services submenu of the app menu.")), content: .system(.services)))
            case .commandBar:
                var item = MenuEntry(RefString(verbatim: String(localized: "menu.view.commandBar", defaultValue: "Command bar…", bundle: .module)), content: .system(.commandBar))
                item.shortcut = .commandBar
                add(item)
            }
        }
        return groups.filter { !$0.isEmpty }
    }

    private static func entry(for command: Command) -> MenuEntry {
        var item = entry(title: command.title, id: command.id, shortcut: command.shortcut)
        item.disabledReason = command.disabledReason
        return item
    }

    private static func entry(title: String, id: String, shortcut: CommandShortcut?) -> MenuEntry {
        var item = MenuEntry(RefString(verbatim: title), content: .command(id))
        item.shortcut = shortcut
        return item
    }

    // MARK: Items

    /// Commands go to `target`, which enables them in `validateMenuItem`; AppKit's own entries go along the responder chain.
    private func items(for section: Section, commands: [String: Command], order: [String]) -> [NSMenuItem] {
        Self.groups(for: section, commands: commands, order: order).enumerated().flatMap { offset, group in (offset > 0 ? [NSMenuItem.separator()] : []) + group.map(item(for:)) }
    }

    private func item(for entry: MenuEntry) -> NSMenuItem {
        let item: NSMenuItem
        switch entry.content {
        case .command(let id):
            item = NSMenuItem(title: entry.title.plain, action: runAction, keyEquivalent: "")
            item.target = target
            item.representedObject = id
            item.toolTip = entry.disabledReason
        case .selector(let action):
            item = NSMenuItem(title: entry.title.plain, action: action, keyEquivalent: "")
        case .system(.recent):
            item = NSMenuItem(title: recentMenu.title, action: nil, keyEquivalent: "")
            item.submenu = recentMenu
        case .system(.services):
            let services = NSMenu(title: entry.title.plain)
            NSApp.servicesMenu = services
            item = NSMenuItem(title: services.title, action: nil, keyEquivalent: "")
            item.submenu = services
        case .system(.commandBar):
            item = NSMenuItem(title: entry.title.plain, action: commandBarAction, keyEquivalent: "")
            item.target = target
        case .action, .submenu:
            return MenuAdapter.item(entry)
        }
        item.keyEquivalent = entry.shortcut?.key ?? ""
        item.keyEquivalentModifierMask = entry.shortcut?.modifiers ?? []
        return item
    }

    /// The shortcut as the menu bar shows it. AppKit adapts key equivalents to the keyboard layout (⇧⌘] reads ⇧⌘Ä on a German keyboard), so the command bar asks the menu instead of drawing its own.
    static func displayedShortcut(of id: String) -> String? {
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] where item.representedObject as? String == id && !item.keyEquivalent.isEmpty {
                return CommandShortcut(item.keyEquivalent, item.keyEquivalentModifierMask).display
            }
        }
        return nil
    }

    private func fillRecents() {
        recentMenu.removeAllItems()
        let paths = recents()
        for path in paths {
            let item = NSMenuItem(title: path.abbreviated, action: openRecentAction, keyEquivalent: "")
            item.target = target
            item.representedObject = path.string
            recentMenu.addItem(item)
        }
        if paths.isEmpty {
            let empty = NSMenuItem(title: String(localized: "menu.file.noRecents", defaultValue: "Nothing opened yet", bundle: .module, comment: "The empty Open Recent menu."), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        }
    }
}
