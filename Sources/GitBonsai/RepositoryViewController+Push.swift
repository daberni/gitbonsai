import Foundation
import GitBonsaiCore
import GitEngine

/// What a push asks and tells in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: PushDelegate {
    // MARK: Decisions

    func pushUpstream(forFirstPushOf branch: Ref, remotes: [Remote]) async -> (remote: Remote, branch: String)? {
        guard let first = remotes.first else { return nil }
        let form = FormSheet(title: LocalizedStringResource("push.setUpstream.title", defaultValue: "Push \(branch.pill)", bundle: .module), confirm: LocalizedStringResource("push.setUpstream.confirm", defaultValue: "Push Branch", bundle: .module))
        form.addChoice(key: "remote", label: LocalizedStringResource("push.setUpstream.remote", defaultValue: "Remote", bundle: .module, comment: "Field label: the remote to push to."), options: remotes.map { ($0.name, .verbatim($0.name)) }, selected: remotes.contains(Remote("origin")) ? "origin" : first.name)
        form.addField(key: "name", label: LocalizedStringResource("push.setUpstream.remoteName", defaultValue: "Branch on the remote", bundle: .module), value: branch.shortName)
        guard let values = await prompter.ask(form), let remote = values.text["remote"].map({ Remote($0) }), let name = values.value("name") else { return nil }
        return (remote, name)
    }

    func pushChoice(forRejected branch: Ref, upstream: Ref, canPullFirst: Bool, error: GitError) async -> PushUseCase.RejectedChoice {
        var buttons: [Confirmation<PushUseCase.RejectedChoice>.Button] = []
        if canPullFirst {
            buttons.append(.init(title: String(localized: "push.rejected.pullAndPush", defaultValue: "Pull & Push", bundle: .module, comment: "Pulls the new commits, then pushes again."), choice: .pullAndPushAgain))
        }
        let forceHint = String(localized: "push.rejected.force.toolTip", defaultValue: "Overwrites the remote branch with git push --force-with-lease", bundle: .module)
        buttons.append(.init(title: String(localized: "push.rejected.force", defaultValue: "Force Push", bundle: .module), choice: .forceWithLease, isDestructive: true, toolTip: forceHint))
        let summary = LocalizedStringResource("push.rejected.summary", defaultValue: "\(upstream.pill) has commits that \(branch.pill) lacks.", bundle: .module)
        let title = LocalizedStringResource("failure.push.rejected", defaultValue: "Push rejected", bundle: .module)
        return await prompter.chooseFailureAction(title: title, summary: summary, details: error.details, buttons: buttons) ?? .leave
    }

    // MARK: Outcomes

    func pushDidRefuseForce(to upstream: Ref, _ error: Error) {
        let title = LocalizedStringResource("failure.push.forceRejected", defaultValue: "Force push rejected", bundle: .module)
        let summary = LocalizedStringResource("push.forceRejected.summary", defaultValue: "\(upstream.pill) has new commits. They are fetched and shown in the history.", bundle: .module)
        prompter.showSheet(title: title, summary: summary, details: (error as? GitError)?.details)
    }

    func pushDidFail(_ operation: PushUseCase.Operation, _ error: Error) {
        let title: LocalizedStringResource = switch operation {
        case .push: LocalizedStringResource("failure.push.failed", defaultValue: "Push failed", bundle: .module)
        case .forcePush: LocalizedStringResource("failure.push.forceFailed", defaultValue: "Force push failed", bundle: .module)
        case .pushTags: LocalizedStringResource("failure.push.tagsNotPushed", defaultValue: "Tags not pushed", bundle: .module)
        }
        prompter.report(error, title: title)
    }
}
