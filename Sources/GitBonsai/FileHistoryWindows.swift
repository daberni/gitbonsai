import GitBonsaiCore
import AppKit
import GitEngine

/// "Show File History" and "Blame" of a tab, in the file menus and the command bar, and the windows they open, one for each file.
@MainActor
final class FileHistoryWindows: CommandProvider {
    var selectedFiles: () -> [FileSelection] = { [] }
    var onShowInGraph: ((ObjectName) -> Void)?
    private(set) var windows: [FileHistoryWindowController] = []
    private static let entries = [(CommandSpec.fileHistory, false), (.blame, true)]
    private let context: TabContext
    private let staging: StagingUseCase
    private let copier: CopyCommands

    init(context: TabContext, staging: StagingUseCase, copier: CopyCommands) {
        self.context = context
        self.staging = staging
        self.copier = copier
    }

    private func start(of file: FileSelection) -> FileHistoryModel.Start? {
        FileHistoryModel.Start(file, status: context.model.state.status)
    }

    // MARK: Commands and menu

    func commands(_ state: CommandRules.State) -> [Command] {
        let files = selectedFiles()
        let start = files.count == 1 ? files.first.flatMap(start(of:)) : nil
        let blocker: CommandRules.Blocker? = state.headSHA == nil ? .noCommits : start == nil ? .noTrackedFileSelected : nil
        return Self.entries.map { spec, blames in
            Command(spec, subtitle: start?.path, blocker: blocker, action: .run { [weak self] in
                if let start { self?.open(start, blames: blames) }
            })
        }
    }

    /// Nothing for files git does not track; for several files the entries stay, disabled.
    func menuItems(_ files: [FileSelection]) -> [MenuEntry] {
        let starts = files.compactMap(start(of:))
        guard let start = starts.first else { return [] }
        let reason: String? = if context.model.state.headSHA == nil { String(localized: CommandRules.Blocker.noCommits.reason) } else if files.count > 1 { String(localized: "files.menu.historyOneAtATime", defaultValue: "History and Blame open one file at a time", bundle: .module) } else { nil }
        return Self.entries.map { spec, blames in
            MenuEntry.action(spec.title, disabledBecause: reason) { [weak self] in self?.open(start, blames: blames) }
        }
    }

    // MARK: Windows

    func open(_ start: FileHistoryModel.Start, blames: Bool) {
        // By today's name: another file may have had the same one before.
        let controller = windows.first { $0.model.path == start.path || $0.model.start == start } ?? makeWindow(start)
        controller.open(start, blames: blames)
        controller.showWindow(nil)
    }

    private func makeWindow(_ start: FileHistoryModel.Start) -> FileHistoryWindowController {
        let controller = FileHistoryWindowController(context: context, staging: staging, copier: copier, start: start, parent: context.lifecycle.window)
        controller.onShowInGraph = { [weak self] commit in self?.onShowInGraph?(commit) }
        controller.onClosed = { [weak self, weak controller] in self?.windows.removeAll { $0 === controller } }
        windows.append(controller)
        return controller
    }

    func refresh() {
        windows.forEach { $0.refresh() }
    }

    /// The tab closed or shows another worktree.
    func closeAll() {
        windows.forEach { $0.close() }
    }
}
