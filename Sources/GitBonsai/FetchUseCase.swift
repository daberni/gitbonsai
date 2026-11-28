import AppKit
import GitEngine

/// The Fetch button's menu and running the chosen variant. The status line says what ran; a failure shows git's message.
@MainActor
final class FetchUseCase {
    let prompter: any Prompting
    private let viewModel: GraphViewModel
    /// The configured remotes as of the last refresh; a menu has to be built without waiting for git.
    private(set) var remotes: [RemoteName] = []
    /// Called when the configured remotes changed, for instance after `git remote add` in a terminal.
    var onRemotesChanged: (() -> Void)?

    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
    }

    /// Reads the remotes again, for instance after the tab moved or a remote was added.
    func refreshRemotes() {
        let repository = viewModel.repository
        Task {
            guard let list = try? await repository.remotes(), list != remotes else { return }
            remotes = list
            onRemotesChanged?()
        }
    }

    /// All remotes first, then each remote with and without prune, then tags. Each entry shows its git command as tooltip.
    func groups() -> [[MenuEntry]] {
        let all = [entry(LocalizedStringResource("fetch.action.all", defaultValue: "Fetch all Remotes", bundle: .module), .allRemotes)]
        let each = remotes.flatMap { remote in
            [
                entry(LocalizedStringResource("fetch.action.remote", defaultValue: "Fetch \(RefLabel.remote(remote))", bundle: .module), .remote(remote, prune: false)),
                entry(LocalizedStringResource("fetch.action.remotePrune", defaultValue: "Fetch \(RefLabel.remote(remote)) and Prune deleted Branches", bundle: .module), .remote(remote, prune: true)),
            ]
        }
        let tags = [entry(LocalizedStringResource("fetch.action.tags", defaultValue: "Fetch Tags from all Remotes", bundle: .module), .tags)]
        return [all, each, tags]
    }

    func fetch(_ variant: FetchVariant) {
        Task {
            if let error = await viewModel.fetch(variant) {
                prompter.report(error, title: LocalizedStringResource("failure.fetch.failed", defaultValue: "Fetch failed", bundle: .module))
            }
        }
    }

    private func entry(_ title: LocalizedStringResource, _ variant: FetchVariant) -> MenuEntry {
        var entry = MenuEntry(title) { [weak self] in self?.fetch(variant) }
        entry.toolTip = variant.commandLine
        entry.disabledReason = remotes.isEmpty ? UpstreamStatus.noRemote : nil
        return entry
    }
}
