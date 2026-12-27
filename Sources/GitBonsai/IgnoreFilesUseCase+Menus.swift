import Foundation
import GitBonsaiCore
import GitEngine
import System

extension IgnoreFilesUseCase {
    /// "Ignore" for untracked files. Without any it is left out; tracked files among them disable it, with the reason as its tooltip.
    func menuEntries(for files: [FileSelection]) -> [MenuEntry] {
        guard files.contains(where: { $0.source == .untracked }) else { return [] }
        let title = LocalizedStringResource("files.menu.ignore", defaultValue: "Ignore", bundle: .module)
        if let blocker = CommandRules.ignoreFiles(files) { return [.action(title, disabledBecause: blocker.reason.text) {}] }
        return [MenuEntry(title, submenu: [choices(for: files).map(entry)])]
    }

    private func entry(for rules: [IgnoreRule]) -> MenuEntry {
        var entry = MenuEntry(title(of: rules)) { [weak self] in self?.ignore(rules) }
        if rules.count == 1 { entry.toolTip = ".gitignore: \(rules[0].pattern)" }
        return entry
    }

    private func title(of rules: [IgnoreRule]) -> RefString {
        guard rules.count == 1 else { return RefString(LocalizedStringResource("detail.files.count", defaultValue: "\(rules.count) files", bundle: .module)) }
        switch rules[0] {
        case .file(let path): return RefString(marked: Pill.path(FilePath(path).name).marked)
        case .fileExtension(let fileExtension): return RefString(LocalizedStringResource("files.menu.ignoreExtension", defaultValue: "All \(Pill.path("*." + fileExtension)) files", bundle: .module))
        case .folder(let path): return RefString(LocalizedStringResource("files.menu.ignoreFolder", defaultValue: "Folder \(Pill.path(path))", bundle: .module))
        }
    }
}
