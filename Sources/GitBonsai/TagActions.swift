import AppKit
import GitEngine

/// The Tags popover of the sidebar and what can be done with a tag: jump to its commit, check it out, push it, fetch one that is only on a remote, delete it here or on a remote, copy its name.
/// Each tag is marked by where it exists, once the remotes answered; see `TagRows`.
@MainActor
final class TagActions {
    /// Selects a commit in the history.
    var onNavigate: ((ObjectID) -> Void)?
    /// Checks a commit out through the tab's checkout flow, which deals with local changes.
    var onCheckout: ((CheckoutTarget) -> Void)?
    private let prompter: any Prompting
    private let pasteboard: Pasteboard
    let popover: PanelPopover
    private let viewModel: GraphViewModel
    private let runner: ActionRunner
    private let remoteTags = RemoteTagCache()
    private(set) var tags: [Tag] = []
    private(set) var remotes: [RemoteName] = []
    private var localTargets: [RefName: TagTarget] = [:]
    private(set) var rows = TagRows(tags: [], remotes: [])

    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
        runner = context.runner
        pasteboard = context.app.pasteboard
        popover = PanelPopover(list: PanelListView(title: LocalizedStringResource("tag.panel.title", defaultValue: "Tags", bundle: .module), empty: LocalizedStringResource("tag.panel.empty", defaultValue: "No tags", bundle: .module), noMatch: LocalizedStringResource("tag.panel.noMatch", defaultValue: "No matching tags", bundle: .module), filterPlaceholder: LocalizedStringResource("tag.panel.filter", defaultValue: "Filter tags", bundle: .module)))
        let list = popover.list
        list.onSelect = { [weak self] name in self?.jump(to: .tag(name)) }
        // The list names its rows by the tag's short name.
        list.onActivate = { [weak self] id in
            let name = RefName.tag(id)
            guard self?.tag(name) != nil else { return }
            self?.jump(to: name)
            self?.popover.close()
        }
        // A tag only on a remote can only be fetched; the buttons for a local tag make room for "Fetch Tag".
        let isLocal: (String?) -> Bool = { [weak self] id in id.map { self?.tag(.tag($0)) != nil } ?? true }
        list.actions = [
            PanelAction(LocalizedStringResource("tag.action.checkout", defaultValue: "Checkout", bundle: .module), isShown: isLocal) { [weak self] id in self?.checkout(.tag(id)) },
            PanelAction(Self.pushButton, isEnabled: { [weak self] _ in self?.remotes.isEmpty == false }, isShown: isLocal) { [weak self] id in self?.pushFromButton(.tag(id)) },
            PanelAction(Self.fetchButton, isShown: { !isLocal($0) }) { [weak self] id in self?.fetchFromButton(.tag(id)) },
            PanelAction(LocalizedStringResource("common.delete", defaultValue: "Delete", bundle: .module), isDestructive: true, isShown: isLocal) { [weak self] id in self?.deleteLocally(.tag(id)) },
            PanelAction(LocalizedStringResource("tag.action.copyName", defaultValue: "Copy Tag", bundle: .module)) { [pasteboard] name in pasteboard.copy(name) },
        ]
        remoteTags.onChange = { [weak self] in self?.render() }
    }

    /// The footer buttons are found again by their title when several remotes need a menu below them.
    private static let pushButton: LocalizedStringResource = LocalizedStringResource("tag.action.push", defaultValue: "Push Tag", bundle: .module)
    private static let fetchButton: LocalizedStringResource = LocalizedStringResource("tag.action.fetch", defaultValue: "Fetch Tag", bundle: .module)

    /// The list opens once the tags are read; by then the tab may be in the background or closed, and the popover stays away.
    func show(relativeTo rect: NSRect, of view: NSView) {
        Task {
            await reload()
            guard view.window?.isVisible == true, !popover.isShown else { return }
            popover.show(relativeTo: rect, of: view)
        }
    }

    /// Called whenever the tab refreshed; an open list follows. The remotes are kept current for the tag pills' menus also while the list is closed.
    func viewModelChanged() {
        let repository = viewModel.repository
        Task {
            guard popover.isShown else {
                remotes = (try? await repository.remotes()) ?? remotes
                return
            }
            await reload()
        }
    }

    /// Reads the local tags and asks the remotes whose answer is missing or stale; their marks follow when they answer.
    func reload() async {
        let repository = viewModel.repository
        async let loadedTags = try? repository.tags()
        async let loadedRemotes = try? repository.remotes()
        async let loadedTargets = try? repository.localTagTargets()
        tags = await loadedTags ?? []
        remotes = await loadedRemotes ?? []
        localTargets = await loadedTargets ?? [:]
        await remoteTags.refresh(repository: repository, remotes: remotes)
        render()
    }

    private func render() {
        rows = TagRows(tags: tags, remotes: remotes, states: remoteTags.states(for: remotes, local: localTargets))
        let list = popover.list
        list.scopes = rows.scopes
        list.note = remoteTags.note(for: remotes)
        list.isBusy = !isSettled
        list.show(rows.rows)
        popover.fitContent()
    }

    /// No remote is still being asked.
    var isSettled: Bool { remoteTags.pending.isEmpty }

    private func tag(_ name: RefName) -> Tag? { tags.first { $0.ref == name } }

    // MARK: Menu

    /// The list's menu of a tag: a tag only on remotes can be fetched or deleted there; a local one leads with the jump to its commit.
    func groups(for name: RefName) -> [[MenuEntry]] {
        guard let tag = tag(name) else {
            let fetches = rows.remotesOnlyHaving(name).map { remote in MenuEntry(LocalizedStringResource("tag.menu.fetchFrom", defaultValue: "Fetch from \(RefLabel.remote(remote))", bundle: .module)) { [weak self] in self?.fetch(name, from: remote) } }
            let deletes = rows.remotesOnlyHaving(name).map { remote in MenuEntry(LocalizedStringResource("tag.menu.deleteOn", defaultValue: "Delete on \(RefLabel.remote(remote))…", bundle: .module)) { [weak self] in self?.deleteRemotely(name, on: remote) } }
            let copy: [MenuEntry] = [MenuEntry(LocalizedStringResource("tag.menu.copyName", defaultValue: "Copy \(RefLabel.tag(name))", bundle: .module)) { [pasteboard] in pasteboard.copy(name.shortName) }]
            return [fetches, deletes, copy]
        }
        var sections = localTagSections(name, commit: tag.commitID)
        sections.goThere.insert(MenuEntry(LocalizedStringResource("tag.menu.jumpToCommit", defaultValue: "Jump to Commit", bundle: .module)) { [weak self] in self?.jump(to: name) }, at: 0)
        return sections.groups
    }

    /// The actions on a local tag at `commit`, shared by the list and the tag's pill in the history. Push and Delete on a remote follow what each remote has; see `TagRows.remoteOffers`.
    /// `checkout` false leaves the checkout to a menu that offers the commit's own.
    func localTagSections(_ name: RefName, commit: ObjectID, checkout: Bool = true) -> MenuSections {
        var sections = MenuSections()
        let offers = rows.remoteOffers(name, remotes: remotes)
        if checkout { sections.goThere = [MenuEntry(LocalizedStringResource("tag.menu.checkoutDetached", defaultValue: "Checkout (Detached HEAD)", bundle: .module)) { [weak self] in self?.checkout(commit: commit) }.movingHead] }
        sections.sync = offers.compactMap { offer in
            switch offer.push {
            case nil: nil
            case .add: MenuEntry(LocalizedStringResource("tag.menu.pushTo", defaultValue: "Push \(RefLabel.tag(name)) to \(RefLabel.remote(offer.remote))", bundle: .module)) { [weak self] in self?.push(name, to: offer.remote) }
            case .replace: MenuEntry(LocalizedStringResource("tag.menu.pushReplace", defaultValue: "Push \(RefLabel.tag(name)) to \(RefLabel.remote(offer.remote)) (replace)…", bundle: .module)) { [weak self] in self?.replace(name, on: offer.remote) }
            }
        }
        sections.copy = [MenuEntry(LocalizedStringResource("tag.menu.copyName", defaultValue: "Copy \(RefLabel.tag(name))", bundle: .module)) { [pasteboard] in pasteboard.copy(name.shortName) }]
        sections.remove = [MenuEntry(LocalizedStringResource("tag.menu.delete", defaultValue: "Delete \(RefLabel.tag(name))", bundle: .module)) { [weak self] in self?.deleteLocally(name) }] + offers.filter(\.canDelete).map { offer in
            MenuEntry(LocalizedStringResource("tag.menu.deleteOn", defaultValue: "Delete on \(RefLabel.remote(offer.remote))…", bundle: .module)) { [weak self] in self?.deleteRemotely(name, on: offer.remote) }
        }
        return sections
    }

    // MARK: Actions

    private func jump(to name: RefName) {
        guard let tag = tag(name) else { return }
        onNavigate?(tag.commitID)
    }

    private func checkout(_ name: RefName) {
        guard let tag = tag(name) else { return }
        checkout(commit: tag.commitID)
    }

    private func checkout(commit: ObjectID) {
        popover.close()
        onCheckout?(.commit(commit))
    }

    private func pushFromButton(_ name: RefName) {
        chooseRemote(from: Self.pushButton, among: rows.remotesPreferredForPush(name, all: remotes), title: { LocalizedStringResource("tag.menu.to", defaultValue: "To \(RefLabel.remote($0))", bundle: .module) }) { [weak self] remote in self?.push(name, to: remote) }
    }

    private func fetchFromButton(_ name: RefName) {
        chooseRemote(from: Self.fetchButton, among: rows.remotesOnlyHaving(name), title: { LocalizedStringResource("tag.menu.from", defaultValue: "From \(RefLabel.remote($0))", bundle: .module) }) { [weak self] remote in self?.fetch(name, from: remote) }
    }

    /// With one remote the button acts at once; with several it asks which one in a menu below itself.
    private func chooseRemote(from buttonTitle: LocalizedStringResource, among candidates: [RemoteName], title: (RemoteName) -> LocalizedStringResource, perform: @escaping (RemoteName) -> Void) {
        guard candidates.count > 1, let button = popover.list.footerButtons.first(where: { $0.title == buttonTitle.text }) else {
            if let remote = candidates.first { perform(remote) }
            return
        }
        let menu = NSMenu()
        for remote in candidates { menu.addItem(ActionMenuItem(title(remote)) { perform(remote) }) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + Theme.Space.xs), in: button)
    }

    func fetch(_ name: RefName, from remote: RemoteName) {
        runner.run(failure: LocalizedStringResource("failure.tag.notFetched", defaultValue: "Tag not fetched", bundle: .module), note: "git fetch --no-tags \(remote) \(name):\(name)") { try await $0.fetchTag(name, from: remote) }
    }

    func push(_ name: RefName, to remote: RemoteName) {
        runner.run(failure: LocalizedStringResource("failure.tag.notPushed", defaultValue: "Tag not pushed", bundle: .module), note: "git push \(remote) \(name)") { try await $0.pushTag(name, to: remote) }
    }

    /// The remote's tag points elsewhere; only a force push replaces it, so it asks first.
    private func replace(_ name: RefName, on remote: RemoteName) {
        Task {
            guard await confirm(LocalizedStringResource("tag.replaceRemote.title", defaultValue: "Replace Tag on Remote?", bundle: .module), names: RefString(marked: RefLabel.tag(name) + " " + RefLabel.remote(remote)), button: LocalizedStringResource("tag.replaceRemote.confirm", defaultValue: "Replace", bundle: .module)) else { return }
            runner.run(failure: LocalizedStringResource("failure.tag.notPushed", defaultValue: "Tag not pushed", bundle: .module), note: "git push --force \(remote) \(name)") { try await $0.pushTag(name, to: remote, force: true) }
        }
    }

    func deleteLocally(_ name: RefName) {
        // Runs without asking: the status line's Undo puts the tag object back.
        runner.run(failure: LocalizedStringResource("failure.tag.notDeleted", defaultValue: "Tag not deleted", bundle: .module), note: "git tag --delete \(name.shortName)", undo: UndoScope(refs: [name])) { try await $0.deleteTag(name) }
    }

    func deleteRemotely(_ name: RefName, on remote: RemoteName) {
        Task {
            guard await confirm(LocalizedStringResource("tag.deleteRemote.title", defaultValue: "Delete Tag on Remote?", bundle: .module), names: RefString(marked: RefLabel.tag(name) + " " + RefLabel.remote(remote)), button: LocalizedStringResource("tag.deleteRemote.confirm", defaultValue: "Delete on \(remote.rawValue)", bundle: .module)) else { return }
            runner.run(failure: LocalizedStringResource("failure.tag.notDeletedOnRemote", defaultValue: "Tag not deleted on \(RefLabel.remote(remote))", bundle: .module), note: "git push \(remote) --delete \(name)") { try await $0.deleteRemoteTag(name, on: remote) }
        }
    }

    /// The list stays open behind the question and shows the outcome in place.
    private func confirm(_ title: LocalizedStringResource, names: RefString, button: LocalizedStringResource) async -> Bool {
        let runner = runner
        return await popover.stayingOpen { await runner.confirm(title, names: names, button: button) }
    }
}
