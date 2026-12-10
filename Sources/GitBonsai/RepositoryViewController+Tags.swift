import Foundation
import GitBonsaiCore
import GitEngine

/// What the tag actions ask and tell in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: CreateTagDelegate, SyncTagDelegate, DeleteTagDelegate {
    // MARK: Decisions

    func createTagDetails(at target: CreateTagUseCase.Target, subject: String?, annotated: Bool) async -> (name: String, message: String?)? {
        let place = switch target {
        case .commit(let id): id.pill.marked
        case .ref(let ref): ref.pill.marked
        }
        let title: LocalizedStringResource = annotated ? LocalizedStringResource("commit.createTag.annotatedTitle", defaultValue: "Create annotated Tag at \(place)", bundle: .module) : LocalizedStringResource("commit.createTag.title", defaultValue: "Create Tag at \(place)", bundle: .module)
        let form = FormSheet(title: title, info: subject.map { .verbatim($0) }, confirm: LocalizedStringResource("common.create", defaultValue: "Create", bundle: .module))
        form.addField(key: "name", label: LocalizedStringResource("common.name", defaultValue: "Name", bundle: .module), placeholder: "v1.0")
        if annotated { form.addMessage(label: LocalizedStringResource("commit.createTag.message", defaultValue: "Message", bundle: .module)) }
        guard let values = await prompter.ask(form), let name = values.value("name") else { return nil }
        return (name, annotated ? values.text[FormSheet.messageKey] : nil)
    }

    func tagShouldReplace(_ tag: Ref, on remote: Remote) async -> Bool {
        await tagPanel.stayingOpen {
            await prompter.confirm(LocalizedStringResource("tag.replaceRemote.title", defaultValue: "Replace Tag on Remote?", bundle: .module), names: RefString(names: [tag, remote]), button: LocalizedStringResource("tag.replaceRemote.confirm", defaultValue: "Replace", bundle: .module))
        }
    }

    func tagRemotesToDelete(_ tag: Ref, on candidates: [(remote: Remote, isChecked: Bool)], isUnmerged: Bool) async -> [Remote]? {
        await tagPanel.stayingOpen {
            let info: LocalizedStringResource = switch (isUnmerged, candidates.isEmpty) {
            case (true, true): LocalizedStringResource("tag.delete.info.unmerged", defaultValue: "The tag has commits that no branch contains.", bundle: .module)
            case (true, false): LocalizedStringResource("tag.delete.info.unmergedAndRemote", defaultValue: "The tag has commits that no branch contains. Undo brings the local tag back, but not the tag deleted on a remote.", bundle: .module)
            default: LocalizedStringResource("tag.delete.info", defaultValue: "Undo brings the local tag back, but not the tag deleted on a remote.", bundle: .module)
            }
            let form = FormSheet(title: LocalizedStringResource("tag.delete.title", defaultValue: "Delete Tag?", bundle: .module), names: RefString(tag), info: info, confirm: LocalizedStringResource("common.delete", defaultValue: "Delete", bundle: .module), isDestructive: true)
            for candidate in candidates { form.addCheckbox(LocalizedStringResource("tag.delete.alsoOn", defaultValue: "Also delete on \(candidate.remote.pill)", bundle: .module), checked: candidate.isChecked) }
            guard let values = await prompter.ask(form) else { return nil }
            return zip(candidates, values.checked).filter(\.1).map(\.0.remote)
        }
    }

    func tagShouldDelete(_ tag: Ref, on remote: Remote) async -> Bool {
        await tagPanel.stayingOpen {
            await prompter.confirm(LocalizedStringResource("tag.deleteRemote.title", defaultValue: "Delete Tag on Remote?", bundle: .module), names: RefString(names: [tag, remote]), button: LocalizedStringResource("tag.deleteRemote.confirm", defaultValue: "Delete on \(remote.name)", bundle: .module))
        }
    }

    // MARK: Outcomes

    func createTagDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.tag.notCreated", defaultValue: "Tag not created", bundle: .module))
    }

    func tagFetchDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.tag.notFetched", defaultValue: "Tag not fetched", bundle: .module))
    }

    func tagPushDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.tag.notPushed", defaultValue: "Tag not pushed", bundle: .module))
    }

    func tagDeleteDidFail(_ failure: ActionRunner.Failure, on remote: Remote?) {
        let title: LocalizedStringResource = if let remote {
            LocalizedStringResource("failure.tag.notDeletedOnRemote", defaultValue: "Tag not deleted on \(remote.pill)", bundle: .module)
        } else {
            LocalizedStringResource("failure.tag.notDeleted", defaultValue: "Tag not deleted", bundle: .module)
        }
        report(failure, title: title)
    }

    func tagMenu(_ name: Ref) -> [[MenuEntry]] {
        menuGuardingHeadMoves(tagMenuSections(name, commit: nil).groups)
    }

    /// Checking out a tag's commit, from the tag's menu and the tag panel, which closes first.
    func tagCheckoutEntry(_ name: Ref) -> MenuEntry? {
        guard let tag = viewModel.state.snapshot.refs.tag(name) else { return nil }
        let target = CheckoutTarget.commit(tag.commit)
        let blocker = checkout.blocker(for: target)
        return MenuEntry.action(LocalizedStringResource("tag.menu.checkoutDetached", defaultValue: "Checkout (Detached HEAD)", bundle: .module), disabledBecause: blocker?.reason.text) { [weak self] in
            guard let self else { return }
            tagPanel.close()
            checkout.perform(target)
        }
    }

    func tagMenuSections(_ name: Ref, commit: ObjectName?) -> MenuSections {
        let contributors: [any TagMenuContributing] = [syncTag, deleteTag, copyCommands]
        let actions = contributors.reduce(MenuSections()) { $0 + $1.sections(for: name, commit: commit, state: viewModel.state) }
        // The history pill shares the commit's checkout entry.
        guard commit == nil, let checkout = tagCheckoutEntry(name) else { return actions }
        let jump = history.jumpToTagEntry(name)
        return MenuSections(goThere: [jump, checkout]) + actions
    }
}
