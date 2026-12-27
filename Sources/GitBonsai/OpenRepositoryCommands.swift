import AppKit
import System
import GitBonsaiCore
import GitEngine

/// Opening a worktree in the terminal, the editor and Finder, from its menu and the command bar.
@MainActor
struct OpenRepositoryCommands: WorktreeMenuContributing {
    let settings: AppSettings

    func sections(for worktree: Worktree, isShown _: Bool) -> MenuSections {
        guard !worktree.isPrunable else { return MenuSections() }
        let path = worktree.path
        let finder = MenuEntry(LocalizedStringResource("common.showInFinder", defaultValue: "Show in Finder", bundle: .module)) {
            ExternalApps.reveal([URL(fileURLWithPath: path.string)])
        }
        let terminal = MenuEntry(LocalizedStringResource("command.openTerminal.title", defaultValue: "Open in Terminal", bundle: .module)) {
            ExternalApps.openInTerminal(URL(fileURLWithPath: path.string, isDirectory: true), settings: settings)
        }
        return MenuSections(goThere: [finder, terminal])
    }

    func commands(in path: FilePath) -> [Command] {
        let folder = URL(fileURLWithPath: path.string, isDirectory: true)
        let name = path.name
        let terminal = ExternalApps.terminal(settings: settings)
        let editor = ExternalApps.editor(settings: settings)
        return [
            Command(.openTerminal, keywords: [terminal?.app.name].compactMap { $0 }, subtitle: terminal.map { "\(name) · \($0.app.name)" }, disabledReason: terminal == nil ? LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module) : nil, action: .run {
                ExternalApps.openInTerminal(folder, settings: settings)
            }),
            chooseApp(.chooseTerminal, kind: .terminal, folder: folder, context: name, preferred: terminal),
            Command(.openEditor, keywords: [editor?.app.name].compactMap { $0 }, subtitle: editor.map { "\(name) · \($0.app.name)" }, disabledReason: editor == nil ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : nil, action: .run {
                guard let editor else { return }
                ExternalApps.open(folder, in: editor.app, at: editor.url)
            }),
            chooseApp(.chooseEditor, kind: .editor, folder: folder, context: name, preferred: editor),
            Command(.revealInFinder, subtitle: name, action: .run { ExternalApps.reveal([folder]) }),
        ]
    }

    /// The toolbar's Open Editor menu: the editors shown in the settings, the default first and marked, each with its app icon. The first entry is the button's default.
    func editorMenu(in path: FilePath) -> NSMenu {
        menu(apps(.editor, in: path, shortcut: CommandSpec.openEditor.shortcut, none: LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module)))
    }

    /// The toolbar's Open In menu: the terminals shown in the settings, the default first and marked, then Finder.
    func openInMenu(in path: FilePath) -> NSMenu {
        let folder = URL(fileURLWithPath: path.string, isDirectory: true)
        let finder = ActionMenuItem(CommandSpec.revealInFinder.title) { ExternalApps.reveal([folder]) }
        finder.image = sized(NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"))
        shortcut(CommandSpec.revealInFinder.shortcut, on: finder)
        return menu(apps(.terminal, in: path, shortcut: CommandSpec.openTerminal.shortcut, none: LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module)) + [.separator(), finder])
    }

    private func apps(_ kind: ExternalApps.Kind, in path: FilePath, shortcut spec: CommandShortcut?, none: LocalizedStringResource) -> [NSMenuItem] {
        let folder = URL(fileURLWithPath: path.string, isDirectory: true)
        let preferred = ExternalApps.preferred(kind, settings: settings)
        let shown = ExternalApps.shown(kind, settings: settings)
        let ordered = (preferred.map { [$0] } ?? []) + shown.filter { $0.app.bundleID != preferred?.app.bundleID }
        guard !ordered.isEmpty else {
            let item = NSMenuItem(title: none.text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return [item]
        }
        let defaultMark = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.")
        return ordered.map { choice in
            let item = ActionMenuItem(RefString(verbatim: choice.app.name)) { ExternalApps.open(folder, in: choice.app, at: choice.url) }
            item.image = sized(NSWorkspace.shared.icon(forFile: choice.url.path))
            if choice.app.bundleID == preferred?.app.bundleID {
                shortcut(spec, on: item)
                if ordered.count > 1 { item.setTitle(RefString(verbatim: choice.app.name), marker: defaultMark) }
            }
            return item
        }
    }

    private func menu(_ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    private func shortcut(_ shortcut: CommandShortcut?, on item: NSMenuItem) {
        guard let shortcut else { return }
        item.keyEquivalent = shortcut.key
        item.keyEquivalentModifierMask = shortcut.modifiers
    }

    private func sized(_ icon: NSImage) -> NSImage {
        let copy = icon.copy() as! NSImage
        copy.size = NSSize(width: Theme.Icon.regular, height: Theme.Icon.regular)
        return copy
    }

    /// "Open in editor with…" and "Open in terminal with…": the apps checked in the settings, the default marked.
    private func chooseApp(_ spec: CommandSpec, kind: ExternalApps.Kind, folder: URL, context: String, preferred: ExternalApps.Choice?) -> Command {
        let shown = ExternalApps.shown(kind, settings: settings)
        let none: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module)
        let placeholder: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.chooseEditor.searchPlaceholder", defaultValue: "Search editors", bundle: .module) : LocalizedStringResource("command.chooseTerminal.searchPlaceholder", defaultValue: "Search terminals", bundle: .module)
        let defaultMark = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.")
        var command = Command(spec, keywords: shown.map(\.app.name), subtitle: context, disabledReason: shown.isEmpty ? none : nil, action: .choose(placeholder: placeholder) {
            shown.map { choice in
                Command(id: choice.app.bundleID, title: .verbatim(choice.app.name), icon: NSWorkspace.shared.icon(forFile: choice.url.path), subtitle: choice.app.bundleID == preferred?.app.bundleID ? defaultMark : nil, action: .run {
                    ExternalApps.open(folder, in: choice.app, at: choice.url)
                })
            }
        })
        command.searchChoices = shown.map { choice in
            let name = choice.app.name
            let title: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditorIn.title", defaultValue: "Open in editor — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named editor.") : LocalizedStringResource("command.openTerminalIn.title", defaultValue: "Open in terminal — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named terminal.")
            return Command(id: "\(spec.id).\(choice.app.bundleID)", title: title, keywords: command.keywords.filter { !shown.map(\.app.name).contains($0) } + [name], icon: NSWorkspace.shared.icon(forFile: choice.url.path), scope: spec.scope, subtitle: context, action: .run {
                ExternalApps.open(folder, in: choice.app, at: choice.url)
            })
        }
        return command
    }
}
