import Foundation
import System
import GitBonsaiCore
import GitEngine

/// Opening a worktree in the terminal, the editor and Finder, from its menu and the command bar.
@MainActor
struct OpenRepositoryCommands: WorktreeMenuContributing {
    let settings: AppSettings

    func sections(for worktree: Worktree, isShown _: Bool, in _: WorktreeMenuPlace) -> MenuSections {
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
            Command(.openTerminal, keywords: [terminal?.app.name].compactMap { $0 }, context: terminal.map { "\(name) · \($0.app.name)" }, disabledReason: terminal == nil ? LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module) : nil, action: .run {
                ExternalApps.openInTerminal(folder, settings: settings)
            }),
            chooseApp(.chooseTerminal, kind: .terminal, folder: folder, context: name, preferred: terminal),
            Command(.openEditor, keywords: [editor?.app.name].compactMap { $0 }, context: editor.map { "\(name) · \($0.app.name)" }, disabledReason: editor == nil ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : nil, action: .run {
                guard let editor else { return }
                ExternalApps.open(folder, in: editor.app, at: editor.url)
            }),
            chooseApp(.chooseEditor, kind: .editor, folder: folder, context: name, preferred: editor),
            Command(.revealInFinder, context: name, action: .run { ExternalApps.reveal([folder]) }),
        ]
    }

    /// "Open in editor with…" and "Open in terminal with…": the apps checked in the settings, the default marked.
    private func chooseApp(_ spec: CommandSpec, kind: ExternalApps.Kind, folder: URL, context: String, preferred: ExternalApps.Choice?) -> Command {
        let shown = ExternalApps.shown(kind, settings: settings)
        let none: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module)
        let placeholder: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.chooseEditor.searchPlaceholder", defaultValue: "Search editors", bundle: .module) : LocalizedStringResource("command.chooseTerminal.searchPlaceholder", defaultValue: "Search terminals", bundle: .module)
        let defaultMark = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.")
        var command = Command(spec, keywords: shown.map(\.app.name), context: context, disabledReason: shown.isEmpty ? none : nil, action: .choose(placeholder: placeholder) {
            shown.map { choice in
                Command(id: choice.app.bundleID, title: .verbatim(choice.app.name), glyph: .app(choice.url), context: choice.app.bundleID == preferred?.app.bundleID ? defaultMark : nil, action: .run {
                    ExternalApps.open(folder, in: choice.app, at: choice.url)
                })
            }
        })
        command.direct = shown.map { choice in
            let name = choice.app.name
            let title: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditorIn.title", defaultValue: "Open in editor — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named editor.") : LocalizedStringResource("command.openTerminalIn.title", defaultValue: "Open in terminal — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named terminal.")
            return Command(id: "\(spec.id).\(choice.app.bundleID)", title: title, keywords: command.keywords.filter { !shown.map(\.app.name).contains($0) } + [name], glyph: .app(choice.url), scope: spec.scope, context: context, action: .run {
                ExternalApps.open(folder, in: choice.app, at: choice.url)
            })
        }
        return command
    }
}
