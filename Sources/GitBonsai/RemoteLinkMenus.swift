import AppKit
import GitBonsaiCore
import GitEngine

/// "Open … on GitHub" and "Copy … Link" for commits and branches whose remote is on a hosting service.
@MainActor
struct RemoteLinkMenus: CommitMenuContributing, BranchMenuContributing {
    let links: RemoteLinkUseCase
    let copier: CopyCommands

    /// With several remotes that have the commit, each entry opens a submenu of them; with none, the entries say why they cannot run.
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        guard let service = links.commitService?.displayName else { return MenuSections() }
        let commit = row.commit.id
        let found = links.commitLinks(for: commit)
        let openTitle = LocalizedStringResource("commit.menu.openOnHost", defaultValue: "Open Commit on \(service)", bundle: .module, comment: "%@ is a hosting service such as GitHub")
        let copyTitle = LocalizedStringResource("commit.menu.copyLink", defaultValue: "Copy Commit Link", bundle: .module)
        let open: (RemoteLinkUseCase.CommitLink) -> Void = { NSWorkspace.shared.open($0.link.url) }
        let copy: (RemoteLinkUseCase.CommitLink) -> Void = { [copier] in copier.copy($0.link.url.absoluteString, toast: CopyCommands.copiedLink(to: commit.pill)) }
        switch found.count {
        case 0:
            let reason = String(localized: "commit.menu.notOnHost", defaultValue: "No remote on \(service) has this commit yet.", bundle: .module, comment: "%@ is a hosting service such as GitHub")
            return MenuSections(copy: [.action(openTitle, disabledBecause: reason) {}, .action(copyTitle, disabledBecause: reason) {}])
        case 1:
            let only = found[0]
            return MenuSections(copy: [MenuEntry(openTitle) { open(only) }, MenuEntry(copyTitle) { copy(only) }])
        default:
            let entries = { (run: @escaping (RemoteLinkUseCase.CommitLink) -> Void) in found.map { link in MenuEntry(RefString(link.remote)) { run(link) } } }
            return MenuSections(copy: [MenuEntry(openTitle, submenu: [entries(open)]), MenuEntry(copyTitle, submenu: [entries(copy)])])
        }
    }

    /// A remote-tracking pill that shares a local branch's pill leaves the entries to that branch.
    func sections(for menu: BranchMenuContext) -> MenuSections {
        guard !(menu.remote != nil && menu.sharesLocalPill), let link = links.branchLink(for: menu.ref) else { return MenuSections() }
        let service = link.service.displayName
        let url = link.url
        let open = MenuEntry(LocalizedStringResource("branch.menu.openOnHost", defaultValue: "Open Branch on \(service)", bundle: .module, comment: "%@ is a hosting service such as GitHub")) { NSWorkspace.shared.open(url) }
        let copy = MenuEntry(LocalizedStringResource("branch.menu.copyLink", defaultValue: "Copy Branch Link", bundle: .module)) { [copier, ref = menu.ref] in copier.copy(url.absoluteString, toast: CopyCommands.copiedLink(to: ref.pill)) }
        return MenuSections(copy: [open, copy])
    }
}
