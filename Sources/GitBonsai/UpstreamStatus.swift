import GitEngine

/// The checked-out branch's upstream, the configured pull default and the remotes, read again on every change of the tab, so pull and push menus are built without waiting for git.
@MainActor
final class UpstreamStatus {
    private let viewModel: RepositoryViewModel
    private(set) var branch: Ref?
    /// The checked-out branch as last read, with its upstream and the counts against it.
    private(set) var branchState: Branch?
    var upstream: Upstream? { branchState?.upstream }
    private(set) var defaultMode: PullMode = .fastForwardOnly
    private(set) var remotes: [Remote] = []
    /// Called after a refresh, to update the toolbar.
    var onChange: (() -> Void)?
    /// Each refresh starts a new read; only the latest one may change the state.
    private var generation = 0

    init(model: RepositoryViewModel) {
        viewModel = model
    }

    var canPush: Bool { pushBlocked == nil }

    /// Why Pull cannot run: a detached HEAD, or a branch without upstream.
    var pullBlocked: String? {
        guard let branch else { return Self.detached }
        guard upstream != nil else { return String(localized: "toolbar.pull.noUpstream", defaultValue: "\(branch.shortName) has no upstream", bundle: .module, comment: "Tooltip of the disabled Pull button; the argument is the branch.") }
        return nil
    }

    /// Why Push cannot run: no remote to push to, or a detached HEAD.
    var pushBlocked: String? {
        if remotes.isEmpty { return Self.noRemote }
        return branch == nil ? Self.detached : nil
    }

    static var noRemote: String { String(localized: "toolbar.reason.noRemote", defaultValue: "No remote configured", bundle: .module, comment: "Tooltip of a disabled Fetch or Push button or entry.") }
    private static var detached: String { String(localized: "toolbar.reason.detached", defaultValue: "HEAD is detached", bundle: .module, comment: "Tooltip of a disabled Pull or Push button or entry.") }
    /// A branch that could be pushed but has no upstream yet; the Push button marks it.
    var lacksUpstream: Bool { canPush && upstream == nil }

    /// The returned task ends once the state is read, for a caller that pulls right after a checkout.
    @discardableResult
    func refresh() -> Task<Void, Never> {
        generation += 1
        let current = generation
        let repository = viewModel.repository
        let branch = viewModel.currentBranch
        return Task {
            async let read: Branch? = if let branch { await repository.branch(branch) } else { nil }
            async let mode = repository.defaultPullMode()
            async let remotes = (try? repository.remotes()) ?? []
            let state = await (read, mode, remotes)
            guard current == generation else { return }
            self.branch = branch
            (self.branchState, defaultMode, self.remotes) = state
            onChange?()
        }
    }
}
