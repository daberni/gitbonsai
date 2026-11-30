import AppKit
import GitEngine

/// The Tags popover of the sidebar and what can be done with a tag: jump to its commit, check it out, push it, fetch one that is only on a remote, delete it here or on a remote, copy its name.
/// Each tag is marked by where it exists, once the remotes answered; see `TagRows`.
@MainActor
final class TagActions {
    /// Selects a commit in the history.
    var onNavigate: ((ObjectName) -> Void)?
    /// Checks a commit out through the tab's checkout flow, which deals with local changes.
    var onCheckout: ((CheckoutTarget) -> Void)?
    private let prompter: any Prompting
    private let pasteboard: Pasteboard
    let popover: PanelPopover
    private let viewModel: RepositoryViewModel
    private let runner: ActionRunner
    private let remoteTags = RemoteTagCache()
    private(set) var tags: [Tag] = []
    private(set) var remotes: [Remote] = []
    /// The local tags of trees and blobs, which the comparison with the remotes needs too.
    private var otherTags: [Ref: ObjectName] = [:]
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
            let name = Ref.tag(id)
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
            PanelAction(LocalizedStringResource("common.delete", defaultValue: "Delete", bundle: .module), isDestructive: true, isShown: isLocal) { [weak self] id in self?.delete(.tag(id)) },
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
        async let loadedRefs = try? repository.refListing()
        async let loadedRemotes = try? repository.remotes()
        let refs = await loadedRefs
        tags = refs?.tags.sorted { $0.date > $1.date } ?? []
        remotes = await loadedRemotes ?? []
        otherTags = refs?.otherTags ?? [:]
        await remoteTags.refresh(repository: repository, remotes: remotes)
        render()
    }

    private func render() {
        rows = TagRows(tags: tags, remotes: remotes, states: remoteTags.states(for: remotes, local: tags, otherLocal: otherTags))
        let list = popover.list
        list.scopes = rows.scopes
        list.note = remoteTags.note(for: remotes)
        list.isBusy = !isSettled
        list.show(rows.rows)
        popover.fitContent()
    }

    /// No remote is still being asked.
    var isSettled: Bool { remoteTags.pending.isEmpty }

    private func tag(_ name: Ref) -> Tag? { tags.first { $0.ref == name } }

    // MARK: Menu

    /// The list's menu of a tag: a tag only on remotes can be fetched or deleted there; a local one leads with the jump to its commit.
    func groups(for name: Ref) -> [[MenuEntry]] {
        guard let tag = tag(name) else {
            let fetches = rows.remotesOnlyHaving(name).map { remote in MenuEntry(LocalizedStringResource("tag.menu.fetchFrom", defaultValue: "Fetch from \(remote.pill)", bundle: .module)) { [weak self] in self?.fetch(name, from: remote) } }
            let deletes = rows.remotesOnlyHaving(name).map { remote in MenuEntry(LocalizedStringResource("tag.menu.deleteOn", defaultValue: "Delete on \(remote.pill)…", bundle: .module)) { [weak self] in self?.deleteRemotely(name, on: remote) } }
            let copy: [MenuEntry] = [MenuEntry(LocalizedStringResource("tag.menu.copyName", defaultValue: "Copy \(name.pill)", bundle: .module)) { [pasteboard] in pasteboard.copy(name.shortName) }]
            return [fetches, deletes, copy]
        }
        var sections = localTagSections(name, commit: tag.commit)
        sections.goThere.insert(MenuEntry(LocalizedStringResource("tag.menu.jumpToCommit", defaultValue: "Jump to Commit", bundle: .module)) { [weak self] in self?.jump(to: name) }, at: 0)
        return sections.groups
    }

    /// The actions on a local tag at `commit`, shared by the list and the tag's pill in the history. Push follows what each remote has, and Delete asks only when a remote may have the tag too; see `TagRows.remoteOffers`.
    /// `checkout` false leaves the checkout to a menu that offers the commit's own.
    func localTagSections(_ name: Ref, commit: ObjectName, checkout: Bool = true) -> MenuSections {
        var sections = MenuSections()
        let offers = rows.remoteOffers(name, remotes: remotes)
        if checkout { sections.goThere = [MenuEntry(LocalizedStringResource("tag.menu.checkoutDetached", defaultValue: "Checkout (Detached HEAD)", bundle: .module)) { [weak self] in self?.checkout(commit: commit) }.movingHead] }
        sections.sync = offers.compactMap { offer in
            switch offer.push {
            case nil: nil
            case .add: MenuEntry(LocalizedStringResource("tag.menu.pushTo", defaultValue: "Push \(name.pill) to \(offer.remote.pill)", bundle: .module)) { [weak self] in self?.push(name, to: offer.remote) }
            case .replace: MenuEntry(LocalizedStringResource("tag.menu.pushReplace", defaultValue: "Push \(name.pill) to \(offer.remote.pill) (replace)…", bundle: .module)) { [weak self] in self?.replace(name, on: offer.remote) }
            }
        }
        sections.copy = [MenuEntry(LocalizedStringResource("tag.menu.copyName", defaultValue: "Copy \(name.pill)", bundle: .module)) { [pasteboard] in pasteboard.copy(name.shortName) }]
        let asks = offers.contains(where: \.canDelete) || !viewModel.history.isReachableFromHead(commit)
        let deleteTitle: LocalizedStringResource = asks ? LocalizedStringResource("tag.menu.deleteAsking", defaultValue: "Delete \(name.pill)…", bundle: .module) : LocalizedStringResource("tag.menu.delete", defaultValue: "Delete \(name.pill)", bundle: .module)
        sections.remove = [MenuEntry(deleteTitle) { [weak self] in self?.delete(name) }]
        return sections
    }

    // MARK: Actions

    private func jump(to name: Ref) {
        guard let tag = tag(name) else { return }
        onNavigate?(tag.commit)
    }

    private func checkout(_ name: Ref) {
        guard let tag = tag(name) else { return }
        checkout(commit: tag.commit)
    }

    private func checkout(commit: ObjectName) {
        popover.close()
        onCheckout?(.commit(commit))
    }

    private func pushFromButton(_ name: Ref) {
        chooseRemote(from: Self.pushButton, among: rows.remotesPreferredForPush(name, all: remotes), title: { LocalizedStringResource("tag.menu.to", defaultValue: "To \($0.pill)", bundle: .module) }) { [weak self] remote in self?.push(name, to: remote) }
    }

    private func fetchFromButton(_ name: Ref) {
        chooseRemote(from: Self.fetchButton, among: rows.remotesOnlyHaving(name), title: { LocalizedStringResource("tag.menu.from", defaultValue: "From \($0.pill)", bundle: .module) }) { [weak self] remote in self?.fetch(name, from: remote) }
    }

    /// With one remote the button acts at once; with several it asks which one in a menu below itself.
    private func chooseRemote(from buttonTitle: LocalizedStringResource, among candidates: [Remote], title: (Remote) -> LocalizedStringResource, perform: @escaping (Remote) -> Void) {
        guard candidates.count > 1, let button = popover.list.footerButtons.first(where: { $0.title == buttonTitle.text }) else {
            if let remote = candidates.first { perform(remote) }
            return
        }
        let menu = NSMenu()
        for remote in candidates { menu.addItem(ActionMenuItem(title(remote)) { perform(remote) }) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + Theme.Space.xs), in: button)
    }

    func fetch(_ name: Ref, from remote: Remote) {
        runner.run(failure: LocalizedStringResource("failure.tag.notFetched", defaultValue: "Tag not fetched", bundle: .module), note: "git fetch --no-tags \(remote) \(name):\(name)") { try await $0.repository.fetch(.tag(name, remote: remote)) }
    }

    func push(_ name: Ref, to remote: Remote) {
        runner.run(failure: LocalizedStringResource("failure.tag.notPushed", defaultValue: "Tag not pushed", bundle: .module), note: "git push \(remote) \(name)") { try await $0.repository.push(.tag(name, remote: remote, force: false)) }
    }

    /// The remote's tag points elsewhere; only a force push replaces it, so it asks first.
    private func replace(_ name: Ref, on remote: Remote) {
        Task {
            guard await confirm(LocalizedStringResource("tag.replaceRemote.title", defaultValue: "Replace Tag on Remote?", bundle: .module), names: RefString(names: [name, remote]), button: LocalizedStringResource("tag.replaceRemote.confirm", defaultValue: "Replace", bundle: .module)) else { return }
            runner.run(failure: LocalizedStringResource("failure.tag.notPushed", defaultValue: "Tag not pushed", bundle: .module), note: "git push --force \(remote) \(name)") { try await $0.repository.push(.tag(name, remote: remote, force: true)) }
        }
    }

    /// Asks as deleting a branch does: when no branch reaches the tag's commits, or when a remote may have the tag, which the question offers to delete there too. Otherwise it goes at once, undoable from the status line; Undo never brings back a remote's tag.
    func delete(_ name: Ref) {
        let deletions = rows.remoteDeletions(name, remotes: remotes)
        let repository = viewModel.repository
        let prompter = prompter
        Task {
            let isUnmerged: Bool
            do {
                isUnmerged = try await repository.commitsOnlyIn(name) > 0
            } catch {
                return prompter.report(error, title: Self.notDeleted)
            }
            guard isUnmerged || !deletions.isEmpty else { return deleteLocally(name) }
            let info: LocalizedStringResource = switch (isUnmerged, deletions.isEmpty) {
            case (true, true): LocalizedStringResource("tag.delete.info.unmerged", defaultValue: "The tag has commits that no branch contains.", bundle: .module)
            case (true, false): LocalizedStringResource("tag.delete.info.unmergedAndRemote", defaultValue: "The tag has commits that no branch contains. Undo brings the local tag back, but not the tag deleted on a remote.", bundle: .module)
            default: LocalizedStringResource("tag.delete.info", defaultValue: "Undo brings the local tag back, but not the tag deleted on a remote.", bundle: .module)
            }
            let form = ActionForm(title: LocalizedStringResource("tag.delete.title", defaultValue: "Delete Tag?", bundle: .module), names: RefString(marked: name.pill.marked), info: info, confirm: LocalizedStringResource("common.delete", defaultValue: "Delete", bundle: .module))
            for deletion in deletions { form.addCheckbox(LocalizedStringResource("tag.delete.alsoOn", defaultValue: "Also delete on \(deletion.remote.pill)", bundle: .module), checked: deletion.isChecked) }
            form.alert.buttons.first?.hasDestructiveAction = true
            guard let values = await popover.stayingOpen({ await prompter.ask(form) }) else { return }
            let chosen = zip(deletions, values.checked).filter(\.1).map(\.0.remote)
            guard await runner.perform(failure: Self.notDeleted, note: Self.deleteNote(name), undo: UndoScope(refs: [name]), { try await $0.repository.deleteTag(name) }) == nil else { return }
            for remote in chosen { await runner.perform(failure: Self.notDeleted(on: remote), note: Self.deleteNote(name, on: remote)) { try await $0.repository.push(.delete(name, remote: remote)) } }
        }
    }

    private static let notDeleted = LocalizedStringResource("failure.tag.notDeleted", defaultValue: "Tag not deleted", bundle: .module)
    private static func notDeleted(on remote: Remote) -> LocalizedStringResource { LocalizedStringResource("failure.tag.notDeletedOnRemote", defaultValue: "Tag not deleted on \(remote.pill)", bundle: .module) }
    private static func deleteNote(_ name: Ref) -> String { "git tag --delete \(name.shortName)" }
    private static func deleteNote(_ name: Ref, on remote: Remote) -> String { "git push \(remote) --delete \(name)" }

    private func deleteLocally(_ name: Ref) {
        // Runs without asking: the status line's Undo puts the tag object back.
        runner.run(failure: Self.notDeleted, note: Self.deleteNote(name), undo: UndoScope(refs: [name])) { try await $0.repository.deleteTag(name) }
    }

    /// A tag only on remotes is deleted per remote.
    func deleteRemotely(_ name: Ref, on remote: Remote) {
        Task {
            guard await confirm(LocalizedStringResource("tag.deleteRemote.title", defaultValue: "Delete Tag on Remote?", bundle: .module), names: RefString(names: [name, remote]), button: LocalizedStringResource("tag.deleteRemote.confirm", defaultValue: "Delete on \(remote.name)", bundle: .module)) else { return }
            runner.run(failure: Self.notDeleted(on: remote), note: Self.deleteNote(name, on: remote)) { try await $0.repository.push(.delete(name, remote: remote)) }
        }
    }

    /// The list stays open behind the question and shows the outcome in place.
    private func confirm(_ title: LocalizedStringResource, names: RefString, button: LocalizedStringResource) async -> Bool {
        let runner = runner
        return await popover.stayingOpen { await runner.confirm(title, names: names, button: button) }
    }
}
